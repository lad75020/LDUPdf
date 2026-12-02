import CoreGraphics
import Foundation
import PDFKit

nonisolated struct BookmarkStageProduct {
    let bytes: Data
    let bookmarks: [ReaderBookmark]
}

/// Synchronous, stateless PDFKit revision adapter. The existing kernel owns
/// descriptors, actual permission/signature admission, deadline and rollback.
/// IDs are session values bound to a complete preorder list, never PDF metadata.
nonisolated enum BookmarkService {
    private static let maximumNodes = 1_024
    private static let maximumDepth = 32
    private static let maximumTitleBytes = 4_096
    private static let maximumTotalTitleBytes = 1_048_576

    static func inspect(_ bytes: Data, manifest: PageManifest, knownBookmarks: [ReaderBookmark] = [],
        credential: EphemeralPDFCredential? = nil,
        readOnlyOpen: Bool = false,
        safePoint: () throws -> Void) throws -> [ReaderBookmark] {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        return try autoreleasepool {
            try safePoint()
            // Reader bootstrap alone supplies its existing ephemeral credential.
            // A protected empty tree requires an independent authenticated proof;
            // never send ciphertext through the plaintext outline inventory.
            if let credential, try ReaderBookmarkVerifier.validateAuthenticatedNoOutlinesIfEncrypted(
                bytes, manifest: manifest, knownBookmarks: knownBookmarks,
                credential: credential, safePoint: safePoint) {
                try safePoint()
                return []
            }
            let document = try open(bytes, manifest: manifest)
            if readOnlyOpen {
                try ReaderBookmarkVerifier.validateReadOnlyOpen(bytes, manifest: manifest, safePoint: safePoint)
            } else {
                try ReaderBookmarkVerifier.validateInput(bytes, manifest: manifest, safePoint: safePoint)
            }
            let entries = try inventory(document, bytes: bytes, manifest: manifest, safePoint: safePoint)
            let result = try bind(entries, known: knownBookmarks, allowImport: true)
            try safePoint()
            return result
        }
    }

    /// Preferred job wrapper: retain the actual transport/revision binding at
    /// the producer boundary as well as at ReceiverCapabilities and verifier.
    /// The parent integrates this overload at its protected job callsite.
    static func mutate(_ request: FoundationStageRequest, bytes: Data,
        normalizeOutlineLinks: Bool = true, captureSerialized: ((Data) -> Void)? = nil,
        safePoint: () throws -> Void) throws -> BookmarkStageProduct {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        try request.validate()
        guard request.phase == .readerBookmark, let known = request.readerBookmarks,
              Int64(bytes.count) == request.transport.sources[0].byteCount,
              ReceiverCapabilities.hash(bytes) == request.transport.sources[0].revision.contentHash else {
            throw OperationError(code: .sourceChanged)
        }
        return try mutate(request.transport.operation, bytes: bytes, manifest: request.manifest,
            bookmarks: known, normalizeOutlineLinks: normalizeOutlineLinks, captureSerialized: captureSerialized, safePoint: safePoint)
    }

    static func mutate(_ request: OperationRequest, bytes: Data, manifest: PageManifest,
        bookmarks: [ReaderBookmark], normalizeOutlineLinks: Bool = true, captureSerialized: ((Data) -> Void)? = nil,
        safePoint: () throws -> Void) throws -> BookmarkStageProduct {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        return try autoreleasepool {
            try safePoint()
            try request.validate()
            guard case .reader(let command) = request.command else { throw OperationError(code: .unsupportedContent) }
            let document = try open(bytes, manifest: manifest)
            try ReaderBookmarkVerifier.validateInput(bytes, manifest: manifest, safePoint: safePoint)
            // This is defense in depth, never a replacement for kernel policy:
            // SDK owner authentication alone does not override authored flags.
            guard document.allowsDocumentChanges else { throw OperationError(code: .permissionDenied) }
            let entries = try inventory(document, bytes: bytes, manifest: manifest, safePoint: safePoint)
            let bound = try bind(entries, known: bookmarks, allowImport: false)
            var ids = Dictionary(uniqueKeysWithValues: zip(entries, bound).map { (ObjectIdentifier($0.0.node), $0.1.id) })
            let beforePreorder = try outlineFacts(entries, values: bound, manifest: manifest)
            let operationKind: String, selectedID: UUID
            try safePoint()
            switch command {
            case .addBookmark(let id, let title, let anchor):
                operationKind = "add"; selectedID = id
                guard !bound.contains(where: { $0.id == id }) else { throw OperationError(code: .revisionConflict) }
                guard entries.count < maximumNodes else { throw OperationError(code: .resourceLimit) }
                let page = try page(for: anchor, in: document, manifest: manifest)
                // Public PDFDestination authoring exposes XYZ only. Fit import
                // and retention do not authorize fabricating an authored point.
                guard let point = anchor.point else { throw OperationError(code: .unsupportedContent) }
                let root: PDFOutline
                if let existing = document.outlineRoot { root = existing }
                else { root = PDFOutline(); document.outlineRoot = root }
                let node = PDFOutline()
                node.label = title
                node.destination = PDFDestination(page: page, at: CGPoint(x: point.x, y: point.y))
                root.insertChild(node, at: root.numberOfChildren)
                ids[ObjectIdentifier(node)] = id
            case .renameBookmark(let id, let title):
                operationKind = "rename"; selectedID = id
                let index = try selected(id, in: bound)
                guard entries[index].title != title else { throw OperationError(code: .unsupportedContent) }
                entries[index].node.label = title
            case .removeBookmark(let id):
                operationKind = "remove"; selectedID = id
                let index = try selected(id, in: bound), node = entries[index].node
                guard let parent = node.parent else { throw OperationError(code: .verificationFailed) }
                // Delete exactly the selected node. Its children keep their
                // order and become siblings at its former index. No subtree loss.
                let insertionIndex = node.index
                var children: [PDFOutline] = []
                for offset in 0..<node.numberOfChildren {
                    guard let child = node.child(at: offset) else { throw OperationError(code: .verificationFailed) }
                    children.append(child)
                }
                node.removeFromParent()
                for (offset, child) in children.enumerated() {
                    try safePoint()
                    child.removeFromParent()
                    parent.insertChild(child, at: insertionIndex + offset)
                }
                ids.removeValue(forKey: ObjectIdentifier(node))
            default:
                // Navigation consumes inspect's value anchor via the reader
                // query service. It must never produce a mutation receipt.
                throw OperationError(code: .unsupportedContent)
            }
            try safePoint()
            // PDFKit may otherwise serialize its original catalog and omit new
            // outlines. Public page invalidation forces the real outline edit to
            // serialize. A temporary blank is removed immediately; every original
            // page instance/order must survive. This serialization is ONLY the
            // outline payload producer: its unrelated font/page rewrites are
            // excluded when the verified outline delta is applied to the original.
            let pageCount = document.pageCount
            let originals = try (0..<pageCount).map { index -> PDFPage in
                guard let page = document.page(at: index) else { throw OperationError(code: .verificationFailed) }
                return page
            }
            document.insert(PDFPage(), at: pageCount)
            document.removePage(at: pageCount)
            guard document.pageCount == pageCount,
                  originals.enumerated().allSatisfy({ document.page(at: $0.offset) === $0.element }) else {
                throw OperationError(code: .verificationFailed)
            }
            try safePoint()
            let retained = Dictionary(uniqueKeysWithValues: entries.map { (ObjectIdentifier($0.node), $0.anchor) })
            let changed = try nativeEntries(document, manifest: manifest, retained: retained, safePoint: safePoint)
            let expected = try changed.map { entry -> ReaderBookmark in
                guard let id = ids[ObjectIdentifier(entry.node)] else { throw OperationError(code: .verificationFailed) }
                return ReaderBookmark(id: id, title: entry.title, anchor: entry.anchor)
            }
            guard Set(expected.map(\.id)).count == expected.count else { throw OperationError(code: .verificationFailed) }
            guard let serialized = document.dataRepresentation(), !serialized.isEmpty else { throw OperationError(code: .verificationFailed) }
            guard serialized.count <= WorkerTransportCodec.maximumStageBytes else { throw OperationError(code: .resourceLimit) }
            captureSerialized?(serialized)
            try safePoint()
            // Stable identities bind ORIGINAL -> native BEFORE -> native AFTER
            // -> actual serialized forward tree. No request payload reaches the
            // outline application bridge; it receives only operation kind/ID.
            let afterPreorder = try outlineFacts(changed, values: expected, manifest: manifest)
            let output: Data
            if normalizeOutlineLinks {
                output = try PDFEngine.applyGeneratedOutline(source: bytes, candidate: serialized,
                    beforePreorder: beforePreorder, afterPreorder: afterPreorder,
                    operationKind: operationKind, selectedID: selectedID, safePoint: safePoint)
            } else {
                // Production callers use the default. This bypass is accepted
                // solely by DEBUG qualification; the same strict checks follow.
                #if DEBUG
                output = serialized
                #else
                throw OperationError(code: .unsupportedContent)
                #endif
            }
            guard output != bytes else { throw OperationError(code: .verificationFailed) }
            captureSerialized?(output)
            // Refuse serializer loss of outlines, hierarchy, anchor, disclosure
            // and zoom. The parent independently verifies ALL unselected objects
            // before committing this private candidate; no generic loss waiver.
            let reopened = try open(output, manifest: manifest)
            let actual = try inventory(reopened, bytes: output, manifest: manifest, safePoint: safePoint)
            guard try bind(actual, known: expected, allowImport: false) == expected,
                  changed.map(\.shape) == actual.map(\.shape),
                  NSDictionary(dictionary: document.documentAttributes ?? [:]) == NSDictionary(dictionary: reopened.documentAttributes ?? [:]),
                  document.accessPermissions == reopened.accessPermissions,
                  document.isEncrypted == reopened.isEncrypted else { throw OperationError(code: .fidelityRequiresReview) }
            try safePoint()
            return BookmarkStageProduct(bytes: output, bookmarks: expected)
        }
    }

    /// Values captured while the native document owns all outline instances.
    /// UUIDs never enter the PDF. The bridge validates both bounded preorders and
    /// source grammar before touching the separate original application graph.
    private static func outlineFacts(_ entries: [Entry], values: [ReaderBookmark],
        manifest: PageManifest) throws -> [[Any]] {
        guard entries.count == values.count else { throw OperationError(code: .verificationFailed) }
        return try zip(entries, values).map { entry, value in
            guard entry.title == value.title, entry.anchor == value.anchor,
                  let ordinal = manifest.pageIDs.firstIndex(of: entry.anchor.pageID) else {
                throw OperationError(code: .verificationFailed)
            }
            let x: Any = entry.anchor.point.map { $0.x as Any } ?? NSNull()
            let y: Any = entry.anchor.point.map { $0.y as Any } ?? NSNull()
            return [value.id.uuidString, entry.title, ordinal, x, y, entry.shape.depth, entry.shape.open]
        }
    }

    /// No credential is part of this frozen interface. Never unlock with a
    /// guessed password or silently rewrite an encrypted PDF as plaintext.
    private static func open(_ bytes: Data, manifest: PageManifest) throws -> PDFDocument {
        _ = try manifest.validated()
        guard !bytes.isEmpty else { throw OperationError(code: .invalidPDF) }
        guard bytes.count <= WorkerTransportCodec.maximumInputBytes,
              !manifest.pageIDs.isEmpty, manifest.pageIDs.count <= 1_000 else { throw OperationError(code: .resourceLimit) }
        guard let document = PDFDocument(data: bytes) else { throw OperationError(code: .invalidPDF) }
        guard !document.isLocked else { throw OperationError(code: .passwordRequired) }
        guard !document.isEncrypted else { throw OperationError(code: .unsupportedContent) }
        guard document.pageCount == manifest.pageIDs.count else { throw OperationError(code: .revisionConflict) }
        return document
    }
    private static func page(for anchor: ReaderAnchor, in document: PDFDocument, manifest: PageManifest) throws -> PDFPage {
        guard let index = manifest.pageIDs.firstIndex(of: anchor.pageID), let page = document.page(at: index) else {
            throw OperationError(code: .revisionConflict)
        }
        if let point = anchor.point { try validate(point: point, box: page.bounds(for: .mediaBox)) }
        return page
    }
    private static func validate(point: PDFPoint, box: CGRect) throws {
        guard point.x.isFinite, point.y.isFinite, box.origin.x.isFinite, box.origin.y.isFinite,
              box.width.isFinite, box.height.isFinite, box.width > 0, box.height > 0,
              box.maxX.isFinite, box.maxY.isFinite,
              point.x >= box.minX, point.x <= box.maxX, point.y >= box.minY, point.y <= box.maxY else {
            throw OperationError(code: .unsupportedContent)
        }
    }
    private static func selected(_ id: UUID, in bookmarks: [ReaderBookmark]) throws -> Int {
        guard let index = bookmarks.firstIndex(where: { $0.id == id }) else { throw OperationError(code: .revisionConflict) }
        return index
    }
    private static func bind(_ entries: [Entry], known: [ReaderBookmark], allowImport: Bool) throws -> [ReaderBookmark] {
        guard known.count <= maximumNodes else { throw OperationError(code: .resourceLimit) }
        if known.isEmpty && allowImport {
            var used = Set<UUID>()
            return try entries.map { entry in
                let id = UUID()
                guard used.insert(id).inserted else { throw OperationError(code: .verificationFailed) }
                return ReaderBookmark(id: id, title: entry.title, anchor: entry.anchor)
            }
        }
        guard entries.count == known.count, Set(known.map(\.id)).count == known.count else {
            throw OperationError(code: .revisionConflict)
        }
        for (entry, bookmark) in zip(entries, known) {
            guard entry.title == bookmark.title, entry.anchor == bookmark.anchor else { throw OperationError(code: .revisionConflict) }
        }
        return known
    }

    private struct Shape: Equatable { let depth: Int; let children: Int; let open: Bool; let zoom: CGFloat? }
    private struct Entry {
        let node: PDFOutline
        let title: String
        let anchor: ReaderAnchor
        let shape: Shape
    }
    private static func inventory(_ document: PDFDocument, bytes: Data, manifest: PageManifest,
        safePoint: () throws -> Void) throws -> [Entry] {
        // Validate the bounded raw tree before asking PDFKit for native nodes.
        // PDFKit can omit unsupported imported items; none may silently disappear.
        let raw = try rawEntries(bytes, manifest: manifest, safePoint: safePoint)
        let native = try nativeEntries(document, manifest: manifest, rawAnchors: raw.map(\.anchor), safePoint: safePoint)
        guard raw.count == native.count else { throw OperationError(code: .unsupportedContent) }
        for (fact, entry) in zip(raw, native) {
            guard fact.title == entry.title, fact.anchor == entry.anchor, fact.depth == entry.shape.depth else {
                throw OperationError(code: .unsupportedContent)
            }
        }
        return native
    }
    private static func nativeEntries(_ document: PDFDocument, manifest: PageManifest,
        rawAnchors: [ReaderAnchor]? = nil, retained: [ObjectIdentifier: ReaderAnchor] = [:],
        safePoint: () throws -> Void) throws -> [Entry] {
        guard let root = document.outlineRoot else { return [] }
        var seen: Set<ObjectIdentifier> = [ObjectIdentifier(root)]
        var result: [Entry] = [], titleBytes = 0
        func visit(_ parent: PDFOutline, depth: Int) throws {
            guard parent.numberOfChildren <= maximumNodes else { throw OperationError(code: .resourceLimit) }
            for offset in 0..<parent.numberOfChildren {
                try safePoint()
                guard depth <= maximumDepth, result.count < maximumNodes else { throw OperationError(code: .resourceLimit) }
                guard let node = parent.child(at: offset), node.parent === parent,
                      seen.insert(ObjectIdentifier(node)).inserted else { throw OperationError(code: .unsupportedContent) }
                guard let title = node.label, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw OperationError(code: .unsupportedContent)
                }
                titleBytes += title.utf8.count
                guard title.utf8.count <= maximumTitleBytes, titleBytes <= maximumTotalTitleBytes else {
                    throw OperationError(code: .resourceLimit)
                }
                guard node.action == nil || node.action is PDFActionGoTo,
                      let destination = node.destination ?? (node.action as? PDFActionGoTo)?.destination,
                      let destinationPage = destination.page else {
                    throw OperationError(code: .unsupportedContent)
                }
                let ordinal = document.index(for: destinationPage)
                guard manifest.pageIDs.indices.contains(ordinal) else { throw OperationError(code: .unsupportedContent) }
                let admitted: ReaderAnchor?
                if let rawAnchors {
                    guard rawAnchors.indices.contains(result.count) else { throw OperationError(code: .unsupportedContent) }
                    admitted = rawAnchors[result.count]
                } else { admitted = retained[ObjectIdentifier(node)] }
                let anchor: ReaderAnchor
                if let admitted, admitted.kind == .fit {
                    // PDFKit's public destination has no kind accessor. Bind
                    // its real page to independently admitted raw Fit semantics.
                    // The actual serialized /Fit is proved again by the bridge.
                    guard admitted.pageID == manifest.pageIDs[ordinal] else { throw OperationError(code: .unsupportedContent) }
                    anchor = admitted
                } else {
                    anchor = ReaderAnchor(pageID: manifest.pageIDs[ordinal],
                        point: PDFPoint(x: Double(destination.point.x), y: Double(destination.point.y)))
                }
                _ = try page(for: anchor, in: document, manifest: manifest)
                if anchor.kind == .xyz {
                    guard destination.zoom == kPDFDestinationUnspecifiedValue ||
                          (destination.zoom.isFinite && destination.zoom >= 0) else { throw OperationError(code: .unsupportedContent) }
                }
                result.append(Entry(node: node, title: title, anchor: anchor,
                    shape: Shape(depth: depth, children: node.numberOfChildren, open: node.isOpen,
                        zoom: anchor.kind == .fit ? nil : destination.zoom)))
                try visit(node, depth: depth + 1)
            }
        }
        try visit(root, depth: 0)
        return result
    }

    private struct RawEntry { let title: String; let anchor: ReaderAnchor; let depth: Int }
    /// Bounded local XYZ and explicit Fit destinations. Named/null-coordinate/group-only
    /// imported nodes refuse explicitly rather than fabricating a point. No
    /// action is ever performed. /Next action chains and remote actions refuse.
    private static func rawEntries(_ bytes: Data, manifest: PageManifest,
        safePoint: () throws -> Void) throws -> [RawEntry] {
        guard let provider = CGDataProvider(data: bytes as CFData), let document = CGPDFDocument(provider),
              let catalog = document.catalog, document.numberOfPages == manifest.pageIDs.count else {
            throw OperationError(code: .invalidPDF)
        }
        guard let root = try dictionary(catalog, "Outlines") else { return [] }
        // CGPDFDictionaryRef is an opaque SDK reference, not a Swift pointer.
        // Equality-based identity tracking remains bounded by maximumNodes.
        var seen: [CGPDFDictionaryRef] = [root], result: [RawEntry] = [], titleBytes = 0
        func visit(_ parent: CGPDFDictionaryRef, depth: Int) throws {
            var child = try dictionary(parent, "First"), previous: CGPDFDictionaryRef?
            while let node = child {
                try safePoint()
                guard depth <= maximumDepth, result.count < maximumNodes else { throw OperationError(code: .resourceLimit) }
                guard !seen.contains(where: { $0 == node }),
                      try dictionary(node, "Parent") == parent,
                      try dictionary(node, "Prev") == previous else { throw OperationError(code: .unsupportedContent) }
                seen.append(node)
                var title: CGPDFStringRef?
                guard CGPDFDictionaryGetString(node, "Title", &title), let title,
                      CGPDFStringGetLength(title) <= maximumTitleBytes * 4,
                      let decoded = CGPDFStringCopyTextString(title) else { throw OperationError(code: .unsupportedContent) }
                let text = decoded as String
                titleBytes += text.utf8.count
                guard text.utf8.count <= maximumTitleBytes, titleBytes <= maximumTotalTitleBytes else {
                    throw OperationError(code: .resourceLimit)
                }
                let anchor = try rawAnchor(node, document: document, manifest: manifest)
                result.append(RawEntry(title: text, anchor: anchor, depth: depth))
                try visit(node, depth: depth + 1)
                previous = node; child = try dictionary(node, "Next")
            }
            guard try dictionary(parent, "Last") == previous else { throw OperationError(code: .unsupportedContent) }
        }
        try visit(root, depth: 0)
        return result
    }
    private static func rawAnchor(_ node: CGPDFDictionaryRef, document: CGPDFDocument, manifest: PageManifest) throws -> ReaderAnchor {
        let action = try dictionary(node, "A")
        var destination: CGPDFArrayRef?
        if let action {
            var kind: UnsafePointer<CChar>?
            guard !has(node, "Dest"), !has(action, "Next"),
                  CGPDFDictionaryGetName(action, "S", &kind), let kind, String(cString: kind) == "GoTo",
                  CGPDFDictionaryGetArray(action, "D", &destination) else { throw OperationError(code: .unsupportedContent) }
        } else {
            guard CGPDFDictionaryGetArray(node, "Dest", &destination) else { throw OperationError(code: .unsupportedContent) }
        }
        guard let destination, CGPDFArrayGetCount(destination) >= 2 else { throw OperationError(code: .unsupportedContent) }
        var fitPage: CGPDFDictionaryRef?, destinationMode: UnsafePointer<CChar>?
        guard CGPDFArrayGetDictionary(destination, 0, &fitPage), let fitPage,
              CGPDFArrayGetName(destination, 1, &destinationMode), let destinationMode,
              let fitIndex = (0..<document.numberOfPages).first(where: { document.page(at: $0 + 1)?.dictionary == fitPage }) else {
            throw OperationError(code: .unsupportedContent)
        }
        if String(cString: destinationMode) == "Fit" {
            guard CGPDFArrayGetCount(destination) == 2 else { throw OperationError(code: .unsupportedContent) }
            return ReaderAnchor(fitPageID: manifest.pageIDs[fitIndex])
        }
        guard CGPDFArrayGetCount(destination) == 5 else { throw OperationError(code: .unsupportedContent) }
        var page: CGPDFDictionaryRef?, mode: UnsafePointer<CChar>?, x: CGPDFReal = 0, y: CGPDFReal = 0, zoom: CGPDFObjectRef?
        guard CGPDFArrayGetDictionary(destination, 0, &page), let page,
              CGPDFArrayGetName(destination, 1, &mode), let mode, String(cString: mode) == "XYZ",
              CGPDFArrayGetNumber(destination, 2, &x), CGPDFArrayGetNumber(destination, 3, &y),
              CGPDFArrayGetObject(destination, 4, &zoom), let zoom,
              let ordinal = (0..<document.numberOfPages).first(where: { document.page(at: $0 + 1)?.dictionary == page }),
              let nativePage = document.page(at: ordinal + 1) else { throw OperationError(code: .unsupportedContent) }
        if CGPDFObjectGetType(zoom) != .null {
            var scale: CGPDFReal = 0
            guard CGPDFArrayGetNumber(destination, 4, &scale), scale.isFinite, scale >= 0 else {
                throw OperationError(code: .unsupportedContent)
            }
        }
        let point = PDFPoint(x: Double(x), y: Double(y))
        try validate(point: point, box: nativePage.getBoxRect(.mediaBox))
        return ReaderAnchor(pageID: manifest.pageIDs[ordinal], point: point)
    }
    private static func has(_ dictionary: CGPDFDictionaryRef, _ key: String) -> Bool {
        var object: CGPDFObjectRef?
        return CGPDFDictionaryGetObject(dictionary, key, &object)
    }
    private static func dictionary(_ parent: CGPDFDictionaryRef, _ key: String) throws -> CGPDFDictionaryRef? {
        guard has(parent, key) else { return nil }
        var child: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(parent, key, &child), let child else { throw OperationError(code: .unsupportedContent) }
        return child
    }
}
