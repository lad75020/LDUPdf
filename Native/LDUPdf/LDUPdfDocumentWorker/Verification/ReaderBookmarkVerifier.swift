import CoreGraphics
import Foundation
import PDFKit

/// Independent, lane-local admission. PDFKit's returned list is never the source
/// of identity or of the expected tree. No SDK owner escapes this synchronous call.
nonisolated enum ReaderBookmarkVerifier {
    /// Restricted read-only bootstrap proof, not the plaintext T035 tree proof
    /// or permission to edit encrypted outlines. False means plaintext only;
    /// every unproved encrypted case throws. The existing job independently
    /// admits source bytes, signatures, permissions and current bindings first.
    static func validateAuthenticatedNoOutlinesIfEncrypted(_ source: Data, manifest: PageManifest,
        knownBookmarks: [ReaderBookmark], credential: EphemeralPDFCredential,
        safePoint: () throws -> Void) throws -> Bool {
        try ReaderAuthenticatedNoOutlineProof.validateAuthenticatedNoOutlinesIfEncrypted(source,
            manifest: manifest, knownBookmarks: knownBookmarks, credential: credential, safePoint: safePoint)
    }

    /// Refuse malformed original forward/back links and disclosure counters
    /// before PDFKit receives a writable graph. No normalization runs here.
    static func validateInput(_ source: Data, manifest: PageManifest, safePoint: () throws -> Void) throws {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        _ = try Tree(source, manifest: manifest, safePoint: safePoint)
    }

    static func validateReadOnlyOpen(_ source: Data, manifest: PageManifest, safePoint: () throws -> Void) throws {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        _ = try Tree(source, manifest: manifest, allowMissingRootCount: true, safePoint: safePoint)
    }

    static func verify(source: Data, candidate: Data, request: FoundationStageRequest,
        returnedBookmarks: [ReaderBookmark], baseline: FoundationStageInspection,
        safePoint: () throws -> Void) throws -> [ReaderBookmark] {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        try request.validate()
        guard request.phase == .readerBookmark, let known = request.readerBookmarks,
              Int64(source.count) == request.transport.sources[0].byteCount,
              ReceiverCapabilities.hash(source) == request.transport.sources[0].revision.contentHash,
              !candidate.isEmpty, candidate.count <= request.transport.stage.byteLimit else {
            throw OperationError(code: .verificationFailed)
        }
        return try autoreleasepool {
            try safePoint()
            let before = try Tree(source, manifest: request.manifest, safePoint: safePoint)
            let after: Tree
            do { after = try Tree(candidate, manifest: request.manifest, safePoint: safePoint) }
            catch let error as OperationError where error.code == .unsupportedContent || error.code == .invalidPDF {
                // The admitted original is valid. An unsupported/malformed
                // generated candidate is output fidelity failure, not source refusal.
                throw loss()
            }
            guard before.nodes.count == known.count else { throw OperationError(code: .revisionConflict) }
            try ReaderWireAdmission.bookmarks(known, manifest: request.manifest)
            for (node, value) in zip(before.nodes, known) {
                guard node.title == value.title, node.anchor == value.anchor else {
                    throw OperationError(code: .revisionConflict)
                }
            }
            let expected = try expectation(before, known: known, operation: request.transport.operation)
            guard expected.values == returnedBookmarks, after.nodes.count == expected.order.count else { throw loss() }
            for (index, sourceIndex) in expected.order.enumerated() {
                let actual = after.nodes[index], wanted = expected.values[index]
                guard actual.title == wanted.title, actual.anchor == wanted.anchor,
                      actual.parent == expected.parents[index] else { throw loss() }
                if let sourceIndex, !before.nodes[sourceIndex].children.isEmpty, !actual.children.isEmpty {
                    guard before.nodes[sourceIndex].count.map({ $0 < 0 }) == actual.count.map({ $0 < 0 }) else { throw loss() }
                }
            }
            // Reader-specific CG inventory independently validates backlinks and
            // counters before binding only structural edges to bounded ordinals.
            // All arbitrary payloads and the legacy stream rules remain checked.
            let left = try PDFEngine.readerPreservationInventory(source)
            let right = try PDFEngine.readerPreservationInventory(candidate)
            try proveAttributes(before, after, expected: expected, left: left, right: right,
                source: source, candidate: candidate, safePoint: safePoint)
            try safePoint()
            try PDFEngine.compareReaderTransition(source: source, candidate: candidate, request: request,
                baseline: baseline, structureBefore: withoutOutlines(left), structureAfter: withoutOutlines(right), safePoint: safePoint)
            try safePoint()
            return expected.values
        }
    }

    #if DEBUG
    /// Existing fixed DEBUG modes, only on the actual readerBookmark callsite.
    /// Perturbs a real adapter candidate BEFORE the production proof. No verifier
    /// bypass, mock receipt, wire hook, counter or injected successful outcome.
    static func perturbForQualification(_ product: BookmarkStageProduct,
        mode: FoundationQualificationMode?) throws -> BookmarkStageProduct {
        if let mode, [.readerColorTokenLoss, .readerOutlineFlagsLoss, .readerOutlinePrivateLoss].contains(mode) {
            let bytes = try LDUPdfNativeStage.perturbReaderOutlineQualification(product.bytes, mode: mode.rawValue)
            return BookmarkStageProduct(bytes: bytes, bookmarks: product.bookmarks)
        }
        guard let mode, [.loseMetadata, .loseLink, .changedStream, .loseForm,
            .changedString, .changedNumber, .missingKey, .arrayOrder, .booleanNumber, .changedType].contains(mode) else { return product }
        if [.changedNumber, .missingKey, .loseLink].contains(mode),
           let changed = try perturbFitForQualification(product, mode: mode) { return changed }
        if mode == .booleanNumber || mode == .changedType {
            guard let first = product.bookmarks.first else { throw OperationError(code: .verificationFailed) }
            var values = product.bookmarks
            values[0] = mode == .booleanNumber
                ? ReaderBookmark(id: UUID(), title: first.title, anchor: first.anchor)
                : ReaderBookmark(id: first.id, title: first.title,
                    anchor: ReaderAnchor(pageID: PageID(rawValue: UUID()), point: first.anchor.point))
            return BookmarkStageProduct(bytes: product.bytes, bookmarks: values)
        }
        return try autoreleasepool {
            let document = try PDFKitStage.authenticated(product.bytes, credential: nil)
            switch mode {
            case .loseMetadata: document.documentAttributes = [:]
            case .loseLink:
                guard let page = document.page(at: 0), let annotation = page.annotations.first else { throw loss() }
                page.removeAnnotation(annotation)
            case .changedStream:
                guard let page = document.page(at: 0) else { throw loss() }
                let blank = PDFPage()
                blank.setBounds(page.bounds(for: .mediaBox), for: .mediaBox)
                blank.setBounds(page.bounds(for: .cropBox), for: .cropBox)
                blank.rotation = page.rotation
                document.removePage(at: 0); document.insert(blank, at: 0)
            case .loseForm:
                guard let root = document.outlineRoot, root.numberOfChildren >= 2,
                      let sibling = root.child(at: root.numberOfChildren - 1) else { throw loss() }
                sibling.removeFromParent()
            case .changedString:
                guard let node = document.outlineRoot?.child(at: 0) else { throw loss() }
                node.label = "Unexpected title"
            case .changedNumber:
                guard let node = document.outlineRoot?.child(at: 0), let old = node.destination,
                      let page = old.page else { throw loss() }
                let changed = PDFDestination(page: page, at: CGPoint(x: old.point.x + 1, y: old.point.y))
                changed.zoom = old.zoom; node.destination = changed
            case .missingKey:
                guard let node = document.outlineRoot?.child(at: 0) else { throw loss() }
                node.removeFromParent()
            case .arrayOrder:
                guard let root = document.outlineRoot, let first = root.child(at: 0), let destination = first.destination else { throw loss() }
                let extra = PDFOutline(); extra.label = "Unexpected node"; extra.destination = destination
                root.insertChild(extra, at: root.numberOfChildren)
            default: throw loss()
            }
            // Outline-only mutations do not reliably dirty PDFKit's serializer.
            // Force a real diagnostic byte mutation without adopting/repairing it.
            let count = document.pageCount
            document.insert(PDFPage(), at: count); document.removePage(at: count)
            guard let bytes = document.dataRepresentation() else { throw loss() }
            return BookmarkStageProduct(bytes: bytes, bookmarks: product.bookmarks)
        }
    }

    /// Witness a real final-candidate mutation independently of qpdf/PDFKit.
    /// A failed mutation/precondition/readback is a broken control, never proof
    /// that the production verifier detected fidelity loss.
    private static func perturbFitForQualification(_ product: BookmarkStageProduct,
        mode: FoundationQualificationMode) throws -> BookmarkStageProduct? {
        do {
            return try autoreleasepool {
                guard let provider = CGDataProvider(data: product.bytes as CFData),
                      let document = CGPDFDocument(provider), !document.isEncrypted,
                      (1...1_000).contains(document.numberOfPages) else {
                    throw OperationError(code: .verificationFailed)
                }
                // Private comparison identities only; no wire/schema or file authority.
                let manifest = PageManifest(pageIDs: (0..<document.numberOfPages).map { _ in PageID(rawValue: UUID()) })
                let before = try Tree(product.bytes, manifest: manifest, safePoint: {})
                guard let target = before.nodes.firstIndex(where: { $0.anchor.kind == .fit }) else { return nil }
                let nativeMode: String
                switch mode {
                case .changedNumber: nativeMode = "readerFitDestinationLoss"
                case .missingKey: nativeMode = "readerFitOutlineLoss"
                case .loseLink: nativeMode = "readerFitLinkLoss"
                default: throw OperationError(code: .verificationFailed)
                }
                let bytes = try LDUPdfNativeStage.perturbReaderOutlineQualification(product.bytes, mode: nativeMode)
                guard bytes != product.bytes else { throw OperationError(code: .verificationFailed) }
                let after = try Tree(bytes, manifest: manifest, safePoint: {})
                var order = Array(before.nodes.indices), changedCounts = Set<Int>()
                if mode == .missingKey {
                    order.remove(at: target)
                    var ancestor = before.nodes[target].parent
                    while let index = ancestor {
                        changedCounts.insert(index); ancestor = before.nodes[index].parent
                    }
                }
                guard after.nodes.count == order.count else { throw OperationError(code: .verificationFailed) }
                for (index, original) in order.enumerated() {
                    let old = before.nodes[original], actual = after.nodes[index]
                    var parent = old.parent, anchor = old.anchor
                    if mode == .missingKey {
                        if parent == target { parent = before.nodes[target].parent }
                        parent = parent.map { $0 > target ? $0 - 1 : $0 }
                    } else if mode == .changedNumber, original == target {
                        guard let ordinal = manifest.pageIDs.firstIndex(of: old.anchor.pageID),
                              let page = document.page(at: ordinal + 1) else { throw OperationError(code: .verificationFailed) }
                        let box = page.getBoxRect(.mediaBox)
                        anchor = ReaderAnchor(pageID: old.anchor.pageID, point: PDFPoint(x: Double(box.minX), y: Double(box.minY)))
                    }
                    guard actual.title == old.title, actual.anchor == anchor, actual.parent == parent,
                          actual.unspecifiedZoom == old.unspecifiedZoom,
                          changedCounts.contains(original) || actual.count == old.count else {
                        throw OperationError(code: .verificationFailed)
                    }
                    if changedCounts.contains(original), !old.children.isEmpty, !actual.children.isEmpty {
                        guard old.count.map({ $0 < 0 }) == actual.count.map({ $0 < 0 }) else {
                            throw OperationError(code: .verificationFailed)
                        }
                    }
                }
                if mode == .loseLink {
                    let left = try qualificationLinkInventory(before.document), right = try qualificationLinkInventory(after.document)
                    guard left.borders.count == 1, let selected = left.borders.first, right.borders.isEmpty else {
                        throw OperationError(code: .verificationFailed)
                    }
                    var counts = left.counts; counts[selected.page] -= 1
                    guard counts == right.counts else { throw OperationError(code: .verificationFailed) }
                }
                // The exact byte value witnessed above is the value supplied to
                // verify(). The producer's bookmark values deliberately stay intact.
                return BookmarkStageProduct(bytes: bytes, bookmarks: product.bookmarks)
            }
        } catch {
            throw OperationError(code: .verificationFailed)
        }
    }

    private static func qualificationLinkInventory(_ document: CGPDFDocument) throws -> (counts: [Int], borders: [(page: Int, index: Int)]) {
        var counts: [Int] = [], borders: [(page: Int, index: Int)] = []
        for ordinal in 0..<document.numberOfPages {
            guard let dictionary = document.page(at: ordinal + 1)?.dictionary else { throw OperationError(code: .verificationFailed) }
            guard has(dictionary, "Annots") else { counts.append(0); continue }
            var annotations: CGPDFArrayRef?
            guard CGPDFDictionaryGetArray(dictionary, "Annots", &annotations), let annotations,
                  CGPDFArrayGetCount(annotations) <= 1_000 else { throw OperationError(code: .verificationFailed) }
            counts.append(CGPDFArrayGetCount(annotations))
            for index in 0..<CGPDFArrayGetCount(annotations) {
                var annotation: CGPDFDictionaryRef?, subtype: UnsafePointer<CChar>?
                guard CGPDFArrayGetDictionary(annotations, index, &annotation), let annotation,
                      CGPDFDictionaryGetName(annotation, "Subtype", &subtype), let subtype else {
                    throw OperationError(code: .verificationFailed)
                }
                guard String(cString: subtype) == "Link" else { continue }
                guard !has(annotation, "AP"), !(has(annotation, "Border") && has(annotation, "BS")) else {
                    throw OperationError(code: .verificationFailed)
                }
                var width: CGPDFReal = 1
                if has(annotation, "Border") {
                    var border: CGPDFArrayRef?
                    guard CGPDFDictionaryGetArray(annotation, "Border", &border), let border,
                          CGPDFArrayGetCount(border) == 3, CGPDFArrayGetNumber(border, 2, &width) else {
                        throw OperationError(code: .verificationFailed)
                    }
                } else if has(annotation, "BS") {
                    var style: CGPDFDictionaryRef?
                    guard CGPDFDictionaryGetDictionary(annotation, "BS", &style), let style else {
                        throw OperationError(code: .verificationFailed)
                    }
                    if has(style, "W"), !CGPDFDictionaryGetNumber(style, "W", &width) {
                        throw OperationError(code: .verificationFailed)
                    }
                }
                guard width.isFinite, width >= 0 else { throw OperationError(code: .verificationFailed) }
                if width > 0 { borders.append((ordinal, index)) }
            }
        }
        return (counts, borders)
    }
    #endif

    private struct Expected {
        let values: [ReaderBookmark]
        let order: [Int?] // Actual source preorder index, nil only for the new node.
        let parents: [Int?] // Candidate preorder parent, nil means root.
        let renamed: Int?
        let countMayChange: Set<Int>
        let rootCountMayChange: Bool
    }
    private static func expectation(_ tree: Tree, known: [ReaderBookmark], operation: OperationRequest) throws -> Expected {
        guard case .reader(let command) = operation.command else { throw loss() }
        var order = tree.nodes.indices.map(Optional.some), values = known
        var parents = tree.nodes.map(\.parent)
        var renamed: Int?, countMayChange = Set<Int>(), rootCountMayChange = false
        switch command {
        case .addBookmark(let id, let title, let anchor):
            rootCountMayChange = true
            guard !known.contains(where: { $0.id == id }) else { throw OperationError(code: .revisionConflict) }
            order.append(nil); parents.append(nil)
            values.append(ReaderBookmark(id: id, title: title, anchor: anchor))
        case .renameBookmark(let id, let title):
            guard let index = known.firstIndex(where: { $0.id == id }) else { throw OperationError(code: .revisionConflict) }
            renamed = index
            values[index] = ReaderBookmark(id: id, title: title, anchor: known[index].anchor)
        case .removeBookmark(let id):
            guard let index = known.firstIndex(where: { $0.id == id }) else { throw OperationError(code: .revisionConflict) }
            rootCountMayChange = true
            var ancestor = tree.nodes[index].parent
            while let current = ancestor {
                countMayChange.insert(current); ancestor = tree.nodes[current].parent
            }
            // Preorder survives splicing. Only direct children change parent.
            var changedParents: [Int?] = []
            for (offset, parent) in parents.enumerated() where offset != index {
                let next = parent == index ? tree.nodes[index].parent : parent
                changedParents.append(next.map { $0 > index ? $0 - 1 : $0 })
            }
            parents = changedParents
            order.remove(at: index); values.remove(at: index)
        default: throw OperationError(code: .unsupportedContent)
        }
        return Expected(values: values, order: order, parents: parents, renamed: renamed,
            countMayChange: countMayChange, rootCountMayChange: rootCountMayChange)
    }

    private static let links: Set<String> = ["Parent", "Prev", "Next", "First", "Last", "Count"]
    private static func proveAttributes(_ before: Tree, _ after: Tree, expected: Expected,
        left: NSArray, right: NSArray, source: Data, candidate: Data, safePoint: () throws -> Void) throws {
        let oldRoot = try outlineRoot(left), newRoot = try outlineRoot(right)
        if let oldRoot {
            guard let newRoot else { throw loss() }
            let ignored = expected.rootCountMayChange ? links : links.subtracting(["Count"])
            let original = oldRoot.filter { !ignored.contains($0.key) }, actual = newRoot.filter { !ignored.contains($0.key) }
            try rejectHiddenParents(original); try rejectHiddenParents(actual)
            guard NSDictionary(dictionary: original).isEqual(to: actual) else {
                throw loss()
            }
        } else if let newRoot {
            // A newly allocated root may contain only its conventional Type and
            // the independently validated tree links/count. No producer metadata.
            let attributes = newRoot.filter { !links.contains($0.key) }
            guard attributes.isEmpty || (attributes.count == 1 &&
                attributes["Type"]?.isEqual(["name", "Outlines"]) == true) else { throw loss() }
        }
        let oldNodes = try canonicalNodes(left, count: before.nodes.count)
        let newNodes = try canonicalNodes(right, count: after.nodes.count)
        // No profile restriction is imposed on PDFs with no retained /C. If
        // either side has one, unsupported containers MUST refuse, never fall
        // back to NSNumber equality (distinct decimals can round identically).
        let needsColorProof = expected.order.enumerated().contains { index, sourceIndex in
            guard let sourceIndex else { return false }
            return oldNodes[sourceIndex]["C"] != nil || newNodes[index]["C"] != nil
        }
        let oldColors: [[Data]?], newColors: [[Data]?]
        if needsColorProof {
            // Unsupported original profiles propagate as source refusals.
            oldColors = try ReaderOutlineColorTokens.read(source, parents: before.nodes.map(\.parent),
                counts: before.nodes.map(\.count), safePoint: safePoint)
            do {
                newColors = try ReaderOutlineColorTokens.read(candidate, parents: after.nodes.map(\.parent),
                    counts: after.nodes.map(\.count), safePoint: safePoint)
            } catch let error as OperationError where error.code == .unsupportedContent {
                throw loss() // Generated unsupported/malformed candidate is fidelity loss.
            }
        } else { oldColors = []; newColors = [] }
        for (index, sourceIndex) in expected.order.enumerated() {
            try safePoint()
            let ignored = sourceIndex.map { expected.countMayChange.contains($0) } == false ? links.subtracting(["Count"]) : links
            var actual = newNodes[index].filter { !ignored.contains($0.key) }
            try rejectHiddenParents(actual)
            if let sourceIndex {
                var original = oldNodes[sourceIndex].filter { !ignored.contains($0.key) }
                try rejectHiddenParents(original)
                if needsColorProof {
                    let oldColor = oldColors[sourceIndex], newColor = newColors[index]
                    guard (original["C"] != nil) == (oldColor != nil),
                          (actual["C"] != nil) == (newColor != nil), oldColor == newColor else { throw loss() }
                    if let oldColor {
                        guard numericColor(original["C"]), numericColor(actual["C"]) else { throw loss() }
                        // Private local comparison view, only at this proven
                        // outline attribute. No PDF mutation or generic number rule.
                        let tag = NSArray(array: ["reader-proven-color-lexemes",
                            oldColor.map { $0.base64EncodedString() }] as [Any])
                        original["C"] = tag; actual["C"] = tag
                    }
                }
                if expected.renamed == sourceIndex {
                    // Only the selected title is permitted to change encoding.
                    original.removeValue(forKey: "Title"); actual.removeValue(forKey: "Title")
                }
                guard NSDictionary(dictionary: original).isEqual(to: actual) else {
                    throw loss()
                }
            } else {
                guard Set(actual.keys) == ["Title", "Dest"] else { throw loss() }
                // Tree independently proved page identity, exact x/y and local
                // XYZ. A fresh PDFDestination's unspecified zoom is null or 0.
                guard after.nodes[index].unspecifiedZoom else { throw loss() }
            }
        }
    }
    private static func numericColor(_ value: NSArray?) -> Bool {
        guard let value, value.count == 2, value[0] as? String == "array",
              let items = value[1] as? NSArray, items.count == 3 else { return false }
        return items.allSatisfy {
            guard let component = $0 as? NSArray, component.count == 2,
                  component[0] as? String == "number", let number = component[1] as? NSNumber,
                  CFGetTypeID(number) != CFBooleanGetTypeID() else { return false }
            return number.doubleValue.isFinite
        }
    }
    /// Reject legacy presence-only values if ever supplied to this reader proof.
    /// The reader inventory traverses custom nested Parent values in full.
    private static func rejectHiddenParents(_ values: [String: NSArray]) throws {
        var budget = 100_000
        func visit(_ array: NSArray, depth: Int) throws {
            budget -= 1
            guard budget >= 0, depth <= 64 else { throw OperationError(code: .resourceLimit) }
            guard !(array.count == 1 && array[0] as? String == "parent") else {
                throw OperationError(code: .unsupportedContent)
            }
            for value in array { if let child = value as? NSArray { try visit(child, depth: depth + 1) } }
        }
        for value in values.values { try visit(value, depth: 0) }
    }
    private static func outlineObject(_ rows: NSArray) throws -> NSArray? {
        var value: NSArray?
        for item in rows {
            guard let row = item as? NSArray, let key = row.firstObject as? String else { throw loss() }
            if key == "Outlines" {
                guard value == nil, row.count == 2, let object = row[1] as? NSArray,
                      object.count == 3, object[0] as? String == "reader-outlines",
                      object[1] is NSArray, object[2] is NSArray else { throw loss() }
                value = object
            }
        }
        return value
    }
    private static func outlineRoot(_ rows: NSArray) throws -> [String: NSArray]? {
        guard let object = try outlineObject(rows), let root = object[1] as? NSArray else { return nil }
        return try dictionary(root)
    }
    private static func canonicalNodes(_ rows: NSArray, count: Int) throws -> [[String: NSArray]] {
        guard let object = try outlineObject(rows) else {
            guard count == 0 else { throw loss() }
            return []
        }
        guard let entries = object[2] as? NSArray, entries.count == count, entries.count <= 1_024 else { throw loss() }
        return try entries.map {
            guard let entry = $0 as? NSArray else { throw loss() }
            return try dictionary(entry)
        }
    }
    private static func dictionary(_ object: NSArray) throws -> [String: NSArray] {
        guard object.count == 2, object[0] as? String == "dictionary", let entries = object[1] as? NSArray,
              entries.count <= 10_000 else { throw loss() }
        var result: [String: NSArray] = [:]
        for entry in entries {
            guard let pair = entry as? NSArray, pair.count == 2, let key = pair[0] as? String,
                  let value = pair[1] as? NSArray, result.updateValue(value, forKey: key) == nil else { throw loss() }
        }
        return result
    }
    private static func withoutOutlines(_ rows: NSArray) throws -> Data {
        // Called only after exact raw-tree and complete attribute proof above.
        try JSONSerialization.data(withJSONObject: rows.filter { ($0 as? NSArray)?.firstObject as? String != "Outlines" })
    }
    private static func loss() -> OperationError { OperationError(code: .fidelityRequiresReview) }

    private struct Node {
        let title: String, anchor: ReaderAnchor
        let parent: Int?, count: Int?, unspecifiedZoom: Bool
        var children: [Int] = []
    }
    private struct Tree {
        let document: CGPDFDocument // Owns all borrowed refs for the entire proof.
        var nodes: [Node] = []
        init(_ bytes: Data, manifest: PageManifest, allowMissingRootCount: Bool = false,
             safePoint: () throws -> Void) throws {
            guard bytes.count <= WorkerTransportCodec.maximumStageBytes,
                  let provider = CGDataProvider(data: bytes as CFData), let document = CGPDFDocument(provider),
                  !document.isEncrypted, let catalog = document.catalog,
                  document.numberOfPages == manifest.pageIDs.count else { throw OperationError(code: .unsupportedContent) }
            self.document = document
            guard let root = try ReaderBookmarkVerifier.child(catalog, "Outlines") else { return }
            guard !ReaderBookmarkVerifier.has(root, "Parent"), !ReaderBookmarkVerifier.has(root, "Prev"),
                  !ReaderBookmarkVerifier.has(root, "Next") else { throw OperationError(code: .unsupportedContent) }
            var seen: [CGPDFDictionaryRef] = [root], titleBytes = 0
            func visit(_ parent: CGPDFDictionaryRef, parentIndex: Int?, depth: Int) throws -> [Int] {
                var item = try ReaderBookmarkVerifier.child(parent, "First"), previous: CGPDFDictionaryRef?
                var children: [Int] = []
                while let node = item {
                    try safePoint()
                    guard depth <= 32, nodes.count < 1_024 else { throw OperationError(code: .resourceLimit) }
                    guard !seen.contains(where: { $0 == node }),
                          try ReaderBookmarkVerifier.child(node, "Parent") == parent,
                          try ReaderBookmarkVerifier.child(node, "Prev") == previous else { throw OperationError(code: .unsupportedContent) }
                    seen.append(node)
                    var string: CGPDFStringRef?
                    guard CGPDFDictionaryGetString(node, "Title", &string), let string,
                          CGPDFStringGetLength(string) <= 16_384,
                          let text = CGPDFStringCopyTextString(string) else { throw OperationError(code: .unsupportedContent) }
                    let title = text as String
                    titleBytes += title.utf8.count
                    guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw OperationError(code: .unsupportedContent) }
                    guard title.utf8.count <= 4_096, titleBytes <= 1_048_576 else { throw OperationError(code: .resourceLimit) }
                    let destination = try ReaderBookmarkVerifier.anchor(node, document: document, manifest: manifest)
                    let index = nodes.count
                    nodes.append(Node(title: title, anchor: destination.0, parent: parentIndex,
                        count: try ReaderBookmarkVerifier.count(node), unspecifiedZoom: destination.1))
                    children.append(index)
                    let nested = try visit(node, parentIndex: index, depth: depth + 1)
                    nodes[index].children = nested
                    previous = node; item = try ReaderBookmarkVerifier.child(node, "Next")
                }
                guard try ReaderBookmarkVerifier.child(parent, "Last") == previous else { throw OperationError(code: .unsupportedContent) }
                return children
            }
            let roots = try visit(root, parentIndex: nil, depth: 0)
            func visible(_ children: [Int]) throws -> Int {
                var total = 0
                for index in children {
                    let node = nodes[index], descendants = try visible(node.children)
                    if node.children.isEmpty {
                        guard node.count == nil || node.count == 0 else { throw OperationError(code: .unsupportedContent) }
                    } else {
                        guard let count = node.count, count != 0, abs(count) == descendants else { throw OperationError(code: .unsupportedContent) }
                    }
                    total += 1
                    if (node.count ?? 0) > 0 { total += descendants }
                }
                return total
            }
            let total = try visible(roots), count = try ReaderBookmarkVerifier.count(root)
            // Read-only import has already proved the tree and computed its visible count.
            // A present but invalid count, including the wrong type, is still refused.
            if allowMissingRootCount, count == nil { return }
            guard (total == 0 && (count == nil || count == 0)) || count == total else { throw OperationError(code: .unsupportedContent) }
        }
    }
    private struct KeyPresence { let key: String; var found = false }
    private static func has(_ dictionary: CGPDFDictionaryRef, _ key: String) -> Bool {
        // Presence must not be inferred from successful indirect resolution.
        var search = KeyPresence(key: key)
        withUnsafeMutablePointer(to: &search) { pointer in
            CGPDFDictionaryApplyFunction(dictionary, { candidate, _, context in
                guard let context else { return }
                let search = context.assumingMemoryBound(to: KeyPresence.self)
                if String(cString: candidate) == search.pointee.key { search.pointee.found = true }
            }, pointer)
        }
        return search.found
    }
    private static func child(_ dictionary: CGPDFDictionaryRef, _ key: String) throws -> CGPDFDictionaryRef? {
        guard has(dictionary, key) else { return nil }
        var value: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(dictionary, key, &value), let value else { throw OperationError(code: .unsupportedContent) }
        return value
    }
    private static func count(_ dictionary: CGPDFDictionaryRef) throws -> Int? {
        guard has(dictionary, "Count") else { return nil }
        var value: CGPDFInteger = 0
        guard CGPDFDictionaryGetInteger(dictionary, "Count", &value), value >= -1_024, value <= 1_024 else {
            throw OperationError(code: .unsupportedContent)
        }
        return Int(value)
    }
    private static func anchor(_ node: CGPDFDictionaryRef, document: CGPDFDocument, manifest: PageManifest) throws -> (ReaderAnchor, Bool) {
        var destination: CGPDFArrayRef?
        if let action = try child(node, "A") {
            var kind: UnsafePointer<CChar>?
            guard !has(node, "Dest"), !has(action, "Next"), CGPDFDictionaryGetName(action, "S", &kind),
                  let kind, String(cString: kind) == "GoTo", CGPDFDictionaryGetArray(action, "D", &destination) else {
                throw OperationError(code: .unsupportedContent)
            }
        } else { guard CGPDFDictionaryGetArray(node, "Dest", &destination) else { throw OperationError(code: .unsupportedContent) } }
        guard let destination, CGPDFArrayGetCount(destination) >= 2 else { throw OperationError(code: .unsupportedContent) }
        var fitPage: CGPDFDictionaryRef?, destinationMode: UnsafePointer<CChar>?
        guard CGPDFArrayGetDictionary(destination, 0, &fitPage), let fitPage,
              CGPDFArrayGetName(destination, 1, &destinationMode), let destinationMode,
              let fitIndex = (0..<document.numberOfPages).first(where: { document.page(at: $0 + 1)?.dictionary == fitPage }) else {
            throw OperationError(code: .unsupportedContent)
        }
        if String(cString: destinationMode) == "Fit" {
            guard CGPDFArrayGetCount(destination) == 2 else { throw OperationError(code: .unsupportedContent) }
            return (ReaderAnchor(fitPageID: manifest.pageIDs[fitIndex]), true)
        }
        guard CGPDFArrayGetCount(destination) == 5 else { throw OperationError(code: .unsupportedContent) }
        var page: CGPDFDictionaryRef?, mode: UnsafePointer<CChar>?, x: CGPDFReal = 0, y: CGPDFReal = 0, zoom: CGPDFObjectRef?
        guard CGPDFArrayGetDictionary(destination, 0, &page), let page,
              CGPDFArrayGetName(destination, 1, &mode), let mode, String(cString: mode) == "XYZ",
              CGPDFArrayGetNumber(destination, 2, &x), CGPDFArrayGetNumber(destination, 3, &y),
              x.isFinite, y.isFinite, CGPDFArrayGetObject(destination, 4, &zoom), let zoom,
              let index = (0..<document.numberOfPages).first(where: { document.page(at: $0 + 1)?.dictionary == page }),
              let target = document.page(at: index + 1) else { throw OperationError(code: .unsupportedContent) }
        let box = target.getBoxRect(.mediaBox)
        guard box.minX.isFinite, box.minY.isFinite, box.maxX.isFinite, box.maxY.isFinite,
              box.width > 0, box.height > 0, x >= box.minX, x <= box.maxX, y >= box.minY, y <= box.maxY else {
            throw OperationError(code: .unsupportedContent)
        }
        var unspecified = true
        if CGPDFObjectGetType(zoom) != .null {
            var scale: CGPDFReal = 0
            guard CGPDFArrayGetNumber(destination, 4, &scale), scale.isFinite, scale >= 0 else { throw OperationError(code: .unsupportedContent) }
            unspecified = scale == 0
        }
        return (ReaderAnchor(pageID: manifest.pageIDs[index], point: PDFPoint(x: Double(x), y: Double(y))), unspecified)
    }
}
