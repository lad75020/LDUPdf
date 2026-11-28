import CoreGraphics
import CoreText
import CryptoKit
import Foundation
import PDFKit
#if T035_TEST_HOST
@testable import LDUPdf
#endif

/// T043 selected /F or /Annots edits on the ORIGINAL graph. Structural output
/// remains provisional until the unchanged independent proof and saved display admit it.
nonisolated enum CommentService {
    private struct Record {
        let reference: T035PDFReference
        let pageReference: T035PDFReference
        let page: Int
        let index: Int
        let id: UUID?
        let flags: Int
        let dictionary: [Data: T035PDFValue]
    }

    static func mutate(_ bytes: Data, operation: OperationRequest, source: WorkerSourceDescriptor,
                       manifest: PageManifest, inspection: FoundationStageInspection,
                       captureOriginal: ((Data) -> Void)? = nil,
                       captureCandidate: ((Data) -> Void)? = nil,
                       safePoint: @escaping () throws -> Void) throws -> Data {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        return try autoreleasepool {
            try safePoint(); try operation.validate(); _ = try manifest.validated()
            try source.revision.validate(); try source.identity.validate()
            guard case .review(let command) = operation.command,
                  let ids = ReviewStageAdmission.mutationIDs(command) else { throw unsupported() }
            try command.validate()
            guard (operation.additionalSources ?? []).isEmpty, operation.consentReceipt == nil,
                  inspection.source == source, source.operationID == operation.operationID,
                  source.sessionID == operation.sessionID, source.revision.revisionID == operation.expectedRevisionID,
                  inspection.pageCount == manifest.pageIDs.count else { throw OperationError(code: .revisionConflict) }
            guard !bytes.isEmpty, bytes.count <= WorkerTransportCodec.maximumInputBytes else { throw OperationError(code: .resourceLimit) }
            let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            guard Int64(bytes.count) == source.byteCount, hash == source.identity.contentHash,
                  hash == source.revision.contentHash else { throw OperationError(code: .sourceChanged) }
            if let output = operation.outputIntent {
                guard output.intent == .newCopy, output.input == source.revision else { throw OperationError(code: .permissionDenied) }
            }
            try PermissionAuthorizer.authorize(.annotate, request: operation, source: source, inspection: inspection.policy)
            try inspection.permissions.authorize(.annotate)
            let facts = try ReviewStageVerifier.native { try LDUPdfNativeStage.inspect(bytes, password: nil) }
            guard (facts["securityRevision"] as? NSNumber)?.intValue == -1,
                  (facts["pageCount"] as? NSNumber)?.intValue == manifest.pageIDs.count,
                  (facts["authoredPermissions"] as? NSNumber)?.uint32Value == inspection.authoredPermissions,
                  (facts["signatureCount"] as? NSNumber)?.intValue == 0,
                  inspection.securityRevision == -1, !inspection.permissions.encrypted,
                  inspection.signatureCount == 0, inspection.certificationPermissions.isEmpty else { throw OperationError(code: .permissionDenied) }
            let syntax = try T035PDFSyntax(bytes, safePoint: safePoint)
            let document = try PDFKitStage.authenticated(bytes, credential: nil)
            guard !document.isEncrypted, document.allowsCommenting,
                  document.pageCount == manifest.pageIDs.count else { throw OperationError(code: .permissionDenied) }
            defer { withExtendedLifetime(document) {} }
            let records = try inventory(bytes, syntax: syntax, document: document, safePoint: safePoint)
            let requested = Set(ids)
            let selected = records.filter { $0.id.map(requested.contains) ?? false }
            guard selected.count == ids.count, Set(selected.compactMap(\.id)) == Set(ids) else { throw OperationError(code: .revisionConflict) }
            let visible: Bool?
            switch command {
            case .setVisibility(_, let value): visible = value
            case .deleteAnnotations: visible = nil
            default: throw unsupported()
            }
            try admitGraph(records, selected: selected, deleting: visible == nil, syntax: syntax, safePoint: safePoint)
            #if DEBUG
            captureOriginal?(bytes)
            #endif
            guard visible == nil || selected.contains(where: { item in
                visible == true ? item.flags & ~(2 | 32) != item.flags : item.flags | 2 != item.flags
            }) else { throw unsupported() }
            // These are observed original occurrences, not caller page hints.
            // The native bridge independently binds every field before writing.
            let selection: [[Any]] = try selected.map { item in
                guard let id = item.id else { throw unsupported() }
                return [item.reference.object, item.reference.generation,
                        item.pageReference.object, item.pageReference.generation,
                        item.page, item.index, id.uuidString, item.flags]
            }
            var cancellation: (any Error)?
            let checkpoint: () -> Bool = {
                do { try safePoint(); return true } catch { cancellation = error; return false }
            }
            let raw: Data
            do {
                raw = try LDUPdfNativeStage.mutateComments(bytes, selection: selection,
                    visible: visible.map { NSNumber(value: $0) }, safePoint: checkpoint)
            } catch {
                if let cancellation { throw cancellation }
                throw ReviewStageVerifier.failure(error)
            }
            guard !raw.isEmpty, raw.count <= WorkerTransportCodec.maximumStageBytes else {
                throw OperationError(code: .resourceLimit)
            }
            #if DEBUG
            captureCandidate?(raw)
            #endif
            // This is the only final acceptance path: original -> structural
            // output, with no SDK bytes, fallback, repair or proof exemption.
            try ReviewStageVerifier.verifyCommentMutation(source: bytes, candidate: raw,
                selected: Dictionary(uniqueKeysWithValues: selected.map { ($0.reference, $0.flags) }),
                visible: visible, safePoint: safePoint)
            let after = try ReviewStageVerifier.native { try LDUPdfNativeStage.inspect(raw, password: nil) }
            guard (after["securityRevision"] as? NSNumber)?.intValue == -1,
                  (after["pageCount"] as? NSNumber)?.intValue == manifest.pageIDs.count,
                  (after["authoredPermissions"] as? NSNumber)?.uint32Value == inspection.authoredPermissions,
                  (after["signatureCount"] as? NSNumber)?.intValue == 0 else { throw ReviewStageVerifier.loss() }
            let reopened = try PDFKitStage.authenticated(raw, credential: nil)
            let saved = try inventory(raw, syntax: T035PDFSyntax(raw, safePoint: safePoint), document: reopened, safePoint: safePoint)
            let surviving = saved.filter { $0.id.map(requested.contains) ?? false }
            if let visible {
                guard surviving.count == ids.count, Set(surviving.compactMap(\.id)) == Set(ids),
                      surviving.allSatisfy({ ($0.flags & (2 | 32) == 0) == visible }) else { throw ReviewStageVerifier.loss() }
            } else { guard surviving.isEmpty else { throw ReviewStageVerifier.loss() } }
            // Exercise the same saved-display primitive used by actual host
            // rendering, on every affected page, before private stage success.
            // The parent still qualifies real host readback/display and commit.
            guard let oldProvider = CGDataProvider(data: bytes as CFData),
                  let oldCG = CGPDFDocument(oldProvider),
                  let newProvider = CGDataProvider(data: raw as CFData),
                  let newCG = CGPDFDocument(newProvider) else { throw ReviewStageVerifier.loss() }
            for pageIndex in Set(selected.map(\.page)).sorted() {
                try safePoint()
                guard let oldPage = oldCG.page(at: pageIndex + 1),
                      let newPage = newCG.page(at: pageIndex + 1) else { throw ReviewStageVerifier.loss() }
                let request = ReaderRenderRequest(pageID: manifest.pageIDs[pageIndex], pixelWidth: 256, pixelHeight: 256)
                _ = try ReaderQueryService.renderSavedDisplay(bytes, page: oldPage, ordinal: pageIndex,
                    pageCount: manifest.pageIDs.count, encrypted: false, request: request, safePoint: safePoint)
                _ = try ReaderQueryService.renderSavedDisplay(raw, page: newPage, ordinal: pageIndex,
                    pageCount: manifest.pageIDs.count, encrypted: false, request: request, safePoint: safePoint)
            }
            try safePoint(); return raw
        }
    }

    /// Align literal objects, CG interpretation and PDFKit objects in page order;
    /// names alone never authorize a mutation or an assumed first-page delta.
    private static func inventory(_ bytes: Data, syntax: T035PDFSyntax, document: PDFDocument,
                                  safePoint: () throws -> Void) throws -> [Record] {
        let pages = try syntax.pageReferences()
        guard let provider = CGDataProvider(data: bytes as CFData), let cg = CGPDFDocument(provider),
              !cg.isEncrypted, cg.numberOfPages == pages.count, document.pageCount == pages.count else { throw unsupported() }
        var result = [Record](), references = Set<T035PDFReference>(), names = Set<Data>(), identities = Set<UUID>()
        for (pageIndex, reference) in pages.enumerated() {
            try safePoint()
            guard let page = document.page(at: pageIndex), let cgPage = cg.page(at: pageIndex + 1),
                  let cgPageDictionary = cgPage.dictionary else { throw unsupported() }
            let items = try syntax.annotations(page: reference)
            var array: CGPDFArrayRef?
            _ = CGPDFDictionaryGetArray(cgPageDictionary, "Annots", &array)
            guard items.count == page.annotations.count, items.count == (array.map { CGPDFArrayGetCount($0) } ?? 0),
                  result.count + items.count <= 4096 else { throw unsupported() }
            for (index, value) in items.enumerated() {
                try safePoint()
                guard case .reference(let ref) = value, references.insert(ref).inserted, let array else { throw unsupported() }
                let d = try syntax.dictionary(value), native = page.annotations[index]
                var raw: CGPDFDictionaryRef?
                guard CGPDFArrayGetDictionary(array, index, &raw), let raw,
                      case .name(let subtype)? = d[syntax.key("Subtype")],
                      let type = String(data: subtype, encoding: .utf8), native.type == type else { throw unsupported() }
                var cgType: UnsafePointer<CChar>?
                guard CGPDFDictionaryGetName(raw, "Subtype", &cgType), let cgType, String(cString: cgType) == type else { throw unsupported() }
                let name = try text("NM", d: d, syntax: syntax, cg: raw)
                guard same(name, native.value(forAnnotationKey: .name) as? String),
                      same(try text("T", d: d, syntax: syntax, cg: raw), native.userName),
                      same(try text("Contents", d: d, syntax: syntax, cg: raw), native.contents) else { throw unsupported() }
                let id = name.flatMap(UUID.init(uuidString:))
                if let name { guard names.insert(Data(name.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 255)] })).inserted else { throw unsupported() } }
                if let id { guard identities.insert(id).inserted else { throw unsupported() } }
                guard let rect = d[syntax.key("Rect")] else { throw unsupported() }
                let numbers = try syntax.array(rect).map { value -> Double in
                    guard case .number(let token) = try syntax.resolve(value), let n = Double(token), n.isFinite,
                          try T035PDFSyntax.sameNumber(token, String(n)) else { throw unsupported() }; return n
                }
                guard numbers.count == 4, numbers[2] > numbers[0], numbers[3] > numbers[1] else { throw unsupported() }
                // Always bind all four literal coordinates to Core Graphics.
                // Text's convenience bounds may describe its icon rather than
                // its stored anchor; this operation never edits either Rect.
                var stored: CGPDFArrayRef?
                guard CGPDFDictionaryGetArray(raw, "Rect", &stored), let stored,
                      CGPDFArrayGetCount(stored) == 4,
                      numbers.indices.allSatisfy({ index in
                          var number: CGPDFReal = 0
                          return CGPDFArrayGetNumber(stored, index, &number) && number == numbers[index]
                      }) else { throw unsupported() }
                let expectedRect = CGRect(x: numbers[0], y: numbers[1], width: numbers[2]-numbers[0], height: numbers[3]-numbers[1])
                guard type == "Text" || native.bounds == expectedRect else { throw unsupported() }
                let flags: Int
                if let f = d[syntax.key("F")] {
                    guard let n = syntax.integer(f), (0...1023).contains(n),
                          (native.value(forAnnotationKey: PDFAnnotationKey(rawValue: "F")) as? NSNumber)?.intValue == n else { throw unsupported() }
                    flags = n
                } else {
                    // PDFKit may synthesize flags for an absent key. Check the
                    // independent stored annotation, not that effective value.
                    var storedFlags: CGPDFObjectRef?
                    guard !CGPDFDictionaryGetObject(raw, "F", &storedFlags) else { throw unsupported() }
                    flags = 0
                }
                if let p = d[syntax.key("P")] { guard p == .reference(reference) else { throw unsupported() } }
                if let reply = d[syntax.key("IRT")] {
                    guard case .reference = reply else { throw unsupported() }
                    let parent = try syntax.dictionary(reply)
                    var cgParent: CGPDFDictionaryRef?
                    guard CGPDFDictionaryGetDictionary(raw, "IRT", &cgParent), let cgParent,
                          try text("NM", d: parent, syntax: syntax, cg: cgParent) != nil else { throw unsupported() }
                    // text() binds CG's actual reply target string bytes to the
                    // literal referenced parent's name, not a caller's graph.
                }
                result.append(Record(reference: ref, pageReference: reference, page: pageIndex, index: index, id: id, flags: flags, dictionary: d))
            }
        }
        return result
    }

    private static func admitGraph(_ records: [Record], selected: [Record], deleting: Bool,
                                   syntax: T035PDFSyntax, safePoint: () throws -> Void) throws {
        let byReference = Dictionary(uniqueKeysWithValues: records.map { ($0.reference, $0) })
        let removed = Set(selected.map(\.reference))
        let types = ["Text", "FreeText", "Highlight", "Underline", "Squiggly", "StrikeOut", "Ink", "Line", "Square", "Circle", "Polygon", "PolyLine", "Stamp"].map { T035PDFValue.name(syntax.key($0)) }
        for item in selected {
            // No implicit helper deletion, actions, attachment detachment,
            // state/group editing, optional content or locked-object editing.
            guard item.flags & (1 | 64 | 128 | 256 | 512) == 0,
                  let type = item.dictionary[syntax.key("Subtype")], types.contains(type),
                  ["Popup", "Parent", "A", "AA", "Dest", "FS", "OC", "State", "StateModel"].allSatisfy({ item.dictionary[syntax.key($0)] == nil }) else { throw unsupported() }
        }
        var parents = [T035PDFReference: T035PDFReference]()
        for item in records {
            try safePoint()
            if let value = item.dictionary[syntax.key("IRT")] {
                guard case .reference(let ref) = value, let parent = byReference[ref], parent.page == item.page,
                      ref != item.reference, item.dictionary[syntax.key("RT")] == nil || item.dictionary[syntax.key("RT")] == .name(syntax.key("R")),
                      let type = item.dictionary[syntax.key("Subtype")], types.contains(type),
                      let parentType = parent.dictionary[syntax.key("Subtype")], types.contains(parentType) else { throw unsupported() }
                if deleting, !removed.contains(item.reference), removed.contains(ref) { throw unsupported() }
                parents[item.reference] = ref
            } else if item.dictionary[syntax.key("RT")] != nil { throw unsupported() }
            // Refuse unsupported incoming helper relationships to selections.
            for key in ["Popup", "Parent"] {
                if case .reference(let ref)? = item.dictionary[syntax.key(key)], removed.contains(ref) { throw unsupported() }
            }
        }
        for item in records {
            var seen = Set<T035PDFReference>(), next: T035PDFReference? = item.reference
            while let ref = next {
                try safePoint(); guard seen.insert(ref).inserted, seen.count <= 4096 else { throw unsupported() }
                next = parents[ref]
            }
        }
    }

    private static func text(_ key: String, d: [Data: T035PDFValue], syntax: T035PDFSyntax,
                             cg: CGPDFDictionaryRef) throws -> String? {
        var string: CGPDFStringRef?
        guard let value = d[syntax.key(key)] else {
            guard !CGPDFDictionaryGetString(cg, key, &string) else { throw unsupported() }; return nil
        }
        guard case .string(let bytes) = try syntax.resolve(value), CGPDFDictionaryGetString(cg, key, &string), let string,
              CGPDFStringGetLength(string) == bytes.count, let pointer = CGPDFStringGetBytePtr(string),
              Data(bytes: pointer, count: bytes.count) == bytes, let text = CGPDFStringCopyTextString(string) else { throw unsupported() }
        return text as String
    }
    private static func same(_ a: String?, _ b: String?) -> Bool { a.map { Array($0.utf16) } == b.map { Array($0.utf16) } }
    private static func unsupported() -> OperationError { OperationError(code: .unsupportedContent) }
}


extension CommentService {
    /// Observes the admitted immutable source; never serializes that document.
    static func read(_ bytes: Data, request: FoundationStageRequest, inspection: FoundationStageInspection,
                     safePoint: @escaping () throws -> Void) throws -> (ReviewCommentListResult, Data?) {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        try ReviewReadAdmission.validate(request); try safePoint()
        let source = request.transport.sources[0], operation = request.transport.operation
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        guard case .review(let command) = operation.command, inspection.source == source,
              Int64(bytes.count) == source.byteCount, hash == source.revision.contentHash,
              source.identity.contentHash == source.revision.contentHash else { throw OperationError(code: .sourceChanged) }
        try PermissionAuthorizer.authorize(.copy, request: operation, source: source, inspection: inspection.policy)
        // Protected reading needs an explicit credential-aware literal reader;
        // this slice does not create a plaintext or decrypted source revision.
        guard !inspection.permissions.encrypted else { throw OperationError(code: .unsupportedContent) }
        let document = try PDFKitStage.authenticated(bytes, credential: nil)
        let syntax = try T035PDFSyntax(bytes, safePoint: safePoint)
        let records = try inventory(bytes, syntax: syntax, document: document, safePoint: safePoint)
        guard document.pageCount == request.manifest.pageIDs.count else { throw OperationError(code: .revisionConflict) }
        try admitGraph(records, selected: [], deleting: false, syntax: syntax, safePoint: safePoint)
        let catalog = Dictionary(uniqueKeysWithValues: records.map { ($0.reference, $0) })
        guard let provider = CGDataProvider(data: bytes as CFData), let cg = CGPDFDocument(provider) else { throw unsupported() }
        var entries = [ReviewCommentListEntry](), total = 0
        func string(_ key: String, _ record: Record) throws -> String? {
            // inventory already binds author/Contents/NM to independent CG and
            // PDFKit. Date strings receive the same raw-byte CG check below.
            guard let page = cg.page(at: record.page + 1), let pd = page.dictionary else { throw unsupported() }
            var array: CGPDFArrayRef?, dictionary: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetArray(pd, "Annots", &array), let array,
                  CGPDFArrayGetDictionary(array, record.index, &dictionary), let dictionary else { throw unsupported() }
            return try text(key, d: record.dictionary, syntax: syntax, cg: dictionary)
        }
        for record in records {
            try safePoint()
            guard record.dictionary[syntax.key("Contents")] != nil else { continue }
            guard let id = record.id, let page = document.page(at: record.page),
                  let type = page.annotations[record.index].type, ReviewReadAdmission.supportedTypes.contains(type),
                  let contents = try string("Contents", record) else { throw unsupported() }
            // Group replies, state responses and helper objects are not silently
            // projected into ordinary comment threads.
            guard ["State", "StateModel", "Parent"].allSatisfy({ record.dictionary[syntax.key($0)] == nil }) else { throw unsupported() }
            let parent: UUID?
            if case .reference(let reference)? = record.dictionary[syntax.key("IRT")] {
                guard let target = catalog[reference], let targetID = target.id,
                      target.dictionary[syntax.key("Contents")] != nil else { throw unsupported() }
                parent = targetID
            } else { parent = nil }
            let author = try string("T", record)
            let created = try ReviewReadAdmission.date(string("CreationDate", record))
            let modified = try ReviewReadAdmission.date(string("M", record))
            let native = page.annotations[record.index]
            guard modified == native.modificationDate else { throw unsupported() }
            guard let rect = record.dictionary[syntax.key("Rect")] else { throw unsupported() }
            let numbers = try syntax.array(rect).map { value -> Double in
                guard case .number(let token) = try syntax.resolve(value), let number = Double(token) else { throw unsupported() }
                return number
            }
            let comment = try ReviewComment(commentID: id, annotationID: id, sessionID: operation.sessionID,
                revisionID: operation.expectedRevisionID, pageID: request.manifest.pageIDs[record.page], parentCommentID: parent,
                text: contents, author: author, createdAt: created, modifiedAt: modified)
            total += contents.utf8.count + (author?.utf8.count ?? 0)
            guard total <= ReviewReadAdmission.maximumTextBytes else { throw OperationError(code: .resourceLimit) }
            entries.append(.init(comment: comment, pageNumber: record.page + 1,
                bounds: .init(x: numbers[0], y: numbers[1], width: numbers[2] - numbers[0], height: numbers[3] - numbers[1]),
                visibility: record.flags & (2 | 32) == 0 ? .visible : .hidden))
        }
        let full = ReviewCommentListResult(sessionID: operation.sessionID, revisionID: operation.expectedRevisionID, entries: entries)
        try ReviewReadAdmission.validate(full, manifest: request.manifest, session: operation.sessionID, revision: operation.expectedRevisionID)
        // Every full-source parent must be an actual supported comment on the
        // same page, before visibility/query filtering can hide it.
        let comments = Dictionary(uniqueKeysWithValues: entries.map { ($0.comment.commentID, $0.comment) })
        for entry in entries {
            if let parent = entry.comment.parentCommentID {
                guard comments[parent]?.pageID == entry.comment.pageID else { throw unsupported() }
            }
        }
        let (filter, sort) = try ReviewReadAdmission.options(command)
        let list = ReviewCommentListResult(sessionID: full.sessionID, revisionID: full.revisionID,
            entries: ReviewReadAdmission.select(entries, filter: filter, sort: sort))
        let output: Data?
        if case .exportComments(let format, _, _) = command {
            switch format {
            case .list: output = try ReviewReadAdmission.jsonLines(list)
            case .pdfNotes: output = try notes(list, safePoint: safePoint)
            }
            guard let output, !output.isEmpty, output.count <= ReviewReadAdmission.maximumArtifactBytes else { throw OperationError(code: .resourceLimit) }
        } else { output = nil }
        try safePoint()
        return (list, output)
    }

    /// Core Text draws only freshly composed presentation pages. No source
    /// page, appearance, attachment, action or metadata is imported or rewritten.
    private static func notes(_ list: ReviewCommentListResult, safePoint: () throws -> Void) throws -> Data {
        let font = CTFontCreateWithName("Helvetica" as CFString, 11, nil)
        let attributes: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font]
        var lines = [CTLine]()
        for paragraph in ReviewReadAdmission.noteLines(list) {
            try safePoint()
            guard !paragraph.contains("\r"), !paragraph.contains("\t") else { throw unsupported() }
            if paragraph.isEmpty { continue }
            let attributed = NSAttributedString(string: paragraph, attributes: attributes)
            let typesetter = CTTypesetterCreateWithAttributedString(attributed)
            var start = 0
            while start < attributed.length {
                try safePoint()
                let count = CTTypesetterSuggestClusterBreak(typesetter, start, 504)
                guard count > 0, count <= attributed.length - start, lines.count < 43 * 256 else { throw OperationError(code: .resourceLimit) }
                let line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count))
                guard CTLineGetTypographicBounds(line, nil, nil, nil) <= 504 else { throw unsupported() }
                // Refuse missing-glyph output. Readback independently requires
                // exact text and actual visible ink inside every extracted line.
                for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                    var glyphs = [CGGlyph](repeating: 0, count: CTRunGetGlyphCount(run))
                    CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
                    guard !glyphs.contains(0) else { throw unsupported() }
                }
                lines.append(line); start += count
            }
        }
        let output = NSMutableData()
        guard let consumer = CGDataConsumer(data: output as CFMutableData) else { throw OperationError(code: .verificationFailed) }
        var media = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(consumer: consumer, mediaBox: &media, nil) else { throw OperationError(code: .verificationFailed) }
        for start in stride(from: 0, to: lines.count, by: 43) {
            try safePoint(); context.beginPDFPage(nil)
            context.setFillColor(gray: 0, alpha: 1); context.textMatrix = .identity
            for index in start..<min(start + 43, lines.count) {
                try safePoint()
                context.textPosition = CGPoint(x: 54, y: CGFloat(738 - (index - start) * 16))
                CTLineDraw(lines[index], context)
            }
            context.endPDFPage()
            guard output.length <= ReviewReadAdmission.maximumArtifactBytes else { throw OperationError(code: .resourceLimit) }
        }
        context.closePDF(); try safePoint()
        return output as Data
    }
}
