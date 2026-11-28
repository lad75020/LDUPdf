import Foundation

nonisolated struct ReviewCommitResult: Sendable {
    let session: DocumentSession
    let delta: EditDelta
    /// Added identity, or the first selected OLD identity for mutation. A removed
    /// identity need not exist in the newly committed annotation inventory.
    let annotationID: UUID
    let visualSignature: VisualSignatureValue?
    let inkErasure: ReviewInkErasureOutcome?

    init(session: DocumentSession, delta: EditDelta, annotationID: UUID,
         visualSignature: VisualSignatureValue?, inkErasure: ReviewInkErasureOutcome? = nil) {
        self.session = session; self.delta = delta; self.annotationID = annotationID
        self.visualSignature = visualSignature; self.inkErasure = inkErasure
    }
}

/// Ephemeral host-only observation of the already verified candidate bytes.
/// Never a worker reply, persisted inventory or authority to delete content.
nonisolated struct ReviewInkErasureOutcome: Sendable {
    let source: OperationSourceBinding
    let revisionID: RevisionID
    let manifest: PageManifest
    let pageID: PageID
    let selectedAnnotationIDs: Set<UUID>
    let removedAnnotationIDs: Set<UUID>
}

/// Read-only projection of an existing supported comment. pageNumber is the
/// one-based source-page ordinal; bounds stay in unrotated PDF user space.
/// A supported imported UUID /NM supplies both comment and annotation identity.
/// An annotation without Contents does not manufacture an empty comment.
nonisolated struct ReviewCommentListEntry: Codable, Sendable, Equatable {

    let comment: ReviewComment
    let pageNumber: Int
    let bounds: PDFRect
    let visibility: ReviewVisibility
}

/// Bound to the inspected immutable revision, never an EditDelta or commit.
/// Filtering uses ReviewFilter's POSIX case-insensitive text/author conjunction;
/// ordering is source page, unrotated Y, X, then comment UUID, as in T040.
nonisolated struct ReviewCommentListResult: Codable, Sendable, Equatable {

    let sessionID: SessionID
    let revisionID: RevisionID
    let entries: [ReviewCommentListEntry]
}

// T043 deterministic read-only export contract.
// .list: JSON Lines, UTF-8 without BOM, compact objects, LF after every record
// including the last. First line: {"schema":"ldupdf.review.comments","version":1}.
// Remaining lines use keys in this order: anchor, annotationID, author,
// commentID, hidden, page, parentCommentID, text. anchor keys: height,width,x,y.
// UUIDs are lowercase strings; absent author/parent is null; page is one-based;
// hidden is a JSON Boolean. Finite geometry uses shortest round-trip decimal
// numbers (integral values without a decimal point, negative zero as 0).
// Strings retain their Unicode scalars, emitting non-ASCII as UTF-8; escape
// quote/backslash and controls with JSON escapes, never slash or HTML escaping.
// No timestamps/session UUIDs/platform newlines; same revision/options => bytes.
// .pdfNotes: newly generated presentation pages, not a rewritten source PDF.
// Heading: "LDUPdf review notes". Each ordered entry has readable lines
// "Comment: <UUID>", "Page: <ordinal>", "Author: <author>",
// "Anchor: [x, y, width, height]", optional "Parent: <UUID>", then exact text.
// UUIDs are lowercase; pagination/blank spacing is presentation-only (the
// two-visible-comment contract fixture fits on one page). Hidden entries are
// omitted unless requested;
// a surviving reply retains its parent identity without pulling a hidden root
// into the output. Neither export changes current/saved revision or history.

/// Uses the existing contentEdit stage/RPC, with the already closed .review
/// command. No new phase, dictionary payload, inventory side map or authority.
nonisolated enum ReviewStageAdmission {
    static func mutationIDs(_ command: ReviewCommand) -> [UUID]? {
        switch command {
        case .setVisibility(let ids, _), .deleteAnnotations(let ids): return ids
        default: return nil
        }
    }
    static func identity(_ command: ReviewCommand) throws -> UUID {
        try command.validate()
        if let ids = mutationIDs(command) { return ids[0] }
        return try selection(command).id
    }
    static func selection(_ command: ReviewCommand) throws -> (page: PageID, id: UUID) {
        try command.validate()
        switch command {
        case .addMarkup(let p, let id, _, _, _, _), .addComment(let p, let id, _, _, _, _, _),
             .addInk(let p, let id, _, _, _, _), .addShape(let p, let id, _, _, _, _),
             .measure(let p, let id, _, _, _), .placeAsset(let p, let id, _, _, _),
             .placeVisualSignature(let p, let id, _, _), .placeFormsVisualSignature(let p, let id, _, _),
             .addAttachment(let p, let id, _, _, _): return (p,id)
        case .eraseInk(let p,let ids,_,_):return(p,ids[0])
        default: throw OperationError(code: .unsupportedContent)
        }
    }
    static func validate(_ request: FoundationStageRequest, command: ReviewCommand) throws {
        guard request.phase == .contentEdit, request.consent == nil, request.readerBookmarks == nil, request.readerRender == nil,
              request.textEditing == nil, request.imageResources == nil, request.imageExtractionDestinationID == nil,
              request.presentation == nil, request.transport.sources.count == 1,
              !request.manifest.pageIDs.isEmpty, request.manifest.pageIDs.count <= 1000,
              (request.transport.operation.additionalSources ?? []).isEmpty, request.transport.operation.consentReceipt == nil else {
            throw OperationError(code: .unsupportedContent)
        }
        #if DEBUG
        guard request.redaction == nil else { throw OperationError(code: .unsupportedContent) }
        #endif
        try command.validate()
        // These commands carry identities only. Resolve their pages from the
        // immutable source in each owner; never invent a caller-supplied page.
        if mutationIDs(command) == nil {
            let selected = try selection(command)
            guard request.manifest.pageIDs.contains(selected.page) else { throw OperationError(code: .revisionConflict) }
        }
        let resources = request.linkAttachmentResources ?? []
        switch command {
        case .addAttachment(_, _, _, let resourceID, let name):
            guard resources.count == 1, let resource = resources.first, resource.descriptor.resourceID == resourceID,
                  Array(resource.descriptor.fileName.utf16) == Array(name.utf16),
                  resource.bytes.count <= LinkAttachmentWireAdmission.maximumInlineResourceBytes else { throw OperationError(code: .permissionDenied) }
            _ = try SelectedAttachmentResource(descriptor: resource.descriptor, bytes: resource.bytes)
        default:
            guard request.linkAttachmentResources == nil else { throw OperationError(code: .unsupportedContent) }
        }
        if let output = request.transport.operation.outputIntent {
            guard output.intent == .newCopy, output.input == request.transport.sources[0].revision else { throw OperationError(code: .permissionDenied) }
        }
    }
}

/// Separate read-only grammar: an existing review command carries all options.
/// No output intent/consent, mutation sideband or destination authority crosses RPC.
nonisolated enum ReviewReadAdmission {
    static let maximumTextBytes = 1_048_576
    static let maximumArtifactBytes: Int64 = 8_388_608
    static let supportedTypes: Set<String> = ["Text", "FreeText", "Highlight", "Underline", "Squiggly", "StrikeOut", "Ink", "Line", "Square", "Circle", "Polygon", "PolyLine", "Stamp"]

    static func options(_ command: ReviewCommand) throws -> (ReviewFilter, ReviewCommentSort) {
        try command.validate()
        switch command {
        case .listComments(let filter, let sort): return (filter, sort)
        case .exportComments(_, let includeHidden, let sort): return (.init(query: nil, author: nil, includeHidden: includeHidden), sort)
        default: throw OperationError(code: .unsupportedContent)
        }
    }
    static func validate(_ request: FoundationStageRequest) throws {
        guard request.phase == .reviewList || request.phase == .reviewExport,
              request.transport.sources.count == 1, !request.manifest.pageIDs.isEmpty,
              request.manifest.pageIDs.count <= 1000, request.comparisonManifests == nil,
              request.consent == nil, request.readerBookmarks == nil, request.readerRender == nil,
              request.textEditing == nil, request.imageResources == nil, request.imageExtractionDestinationID == nil,
              request.linkAttachmentResources == nil, request.presentation == nil, request.pageTransform == nil,
              request.transport.operation.outputIntent == nil, request.transport.operation.consentReceipt == nil,
              (request.transport.operation.additionalSources ?? []).isEmpty,
              case .review(let command) = request.transport.operation.command else { throw OperationError(code: .unsupportedContent) }
        #if DEBUG
        guard request.redaction == nil else { throw OperationError(code: .unsupportedContent) }
        #endif
        _ = try options(command)
        switch (request.phase, command) {
        case (.reviewList, .listComments): break
        case (.reviewExport, .exportComments):
            guard request.transport.stage.byteLimit <= maximumArtifactBytes else { throw OperationError(code: .resourceLimit) }
        default: throw OperationError(code: .unsupportedContent)
        }
    }
    static func validate(_ reply: FoundationStageReply, for request: FoundationStageRequest) throws {
        guard reply.comparison == nil, reply.pageTransform == nil, reply.readerQuery == nil, reply.readerBookmarks == nil,
              reply.readerDescription == nil, reply.readerRender == nil, reply.textEditing == nil,
              reply.imageElement == nil, reply.imageExtraction == nil, reply.contentElements == nil,
              reply.importedPresentations == nil else { throw OperationError(code: .verificationFailed) }
        #if DEBUG
        guard reply.redactionReview == nil, reply.redactionVerification == nil else { throw OperationError(code: .verificationFailed) }
        #endif
        if reply.error != nil {
            guard reply.inspection == nil, reply.stage == nil, reply.reviewComments == nil else { throw OperationError(code: .verificationFailed) }
            return
        }
        guard let inspection = reply.inspection, let list = reply.reviewComments,
              case .review(let command) = request.transport.operation.command else { throw OperationError(code: .verificationFailed) }
        try inspection.validate(for: request)
        try PermissionAuthorizer.authorize(.copy, request: request.transport.operation,
            source: request.transport.sources[0], inspection: inspection.policy)
        try validate(list, manifest: request.manifest, session: request.transport.operation.sessionID,
            revision: request.transport.operation.expectedRevisionID)
        let (filter, sort) = try options(command)
        guard select(list.entries, filter: filter, sort: sort) == list.entries else { throw OperationError(code: .verificationFailed) }
        if request.phase == .reviewExport {
            guard let stage = reply.stage, stage.byteCount > 0,
                  stage.byteCount <= maximumArtifactBytes, stage.byteCount <= request.transport.stage.byteLimit else {
                throw OperationError(code: .verificationFailed)
            }
            try FoundationValueAdmission.hash(stage.contentHash)
        } else if reply.stage != nil { throw OperationError(code: .verificationFailed) }
        guard try JSONEncoder().encode(reply).count <= WorkerTransportCodec.maximumWireBytes - 4096 else {
            throw OperationError(code: .resourceLimit)
        }
    }
    static func validate(_ list: ReviewCommentListResult, manifest: PageManifest, session: SessionID, revision: RevisionID) throws {
        guard list.sessionID == session, list.revisionID == revision, list.entries.count <= 4096 else {
            throw OperationError(code: .revisionConflict)
        }
        var ids = Set<UUID>(), total = 0
        for entry in list.entries {
            let c = entry.comment
            try c.validate(); try ReviewAdmission.rect(entry.bounds)
            guard c.sessionID == session, c.revisionID == revision, c.commentID == c.annotationID,
                  (1...manifest.pageIDs.count).contains(entry.pageNumber),
                  manifest.pageIDs[entry.pageNumber - 1] == c.pageID, ids.insert(c.commentID).inserted else {
                throw OperationError(code: .revisionConflict)
            }
            total += c.text.utf8.count + (c.author?.utf8.count ?? 0)
            guard total <= maximumTextBytes else { throw OperationError(code: .resourceLimit) }
        }
        // A filtered reply may retain a parent identity outside the projection.
        // Validate edges that survive; full graph admission happens BEFORE filtering.
        let rows = Dictionary(uniqueKeysWithValues: list.entries.map { ($0.comment.commentID, $0.comment) })
        var parents = [UUID: UUID]()
        for entry in list.entries {
            if let parent = entry.comment.parentCommentID, let target = rows[parent] {
                guard target.pageID == entry.comment.pageID else { throw OperationError(code: .revisionConflict) }
                parents[entry.comment.commentID] = parent
            }
        }
        try ReviewAdmission.acyclic(ids, parents: parents)
    }
    static func select(_ entries: [ReviewCommentListEntry], filter: ReviewFilter, sort: ReviewCommentSort) -> [ReviewCommentListEntry] {
        let locale = Locale(identifier: "en_US_POSIX")
        return entries.filter { entry in
            if !filter.includeHidden && entry.visibility == .hidden { return false }
            if let author = filter.author, entry.comment.author?.compare(author, options: .caseInsensitive, locale: locale) != .orderedSame { return false }
            if let query = filter.query, !query.isEmpty,
               entry.comment.text.range(of: query, options: .caseInsensitive, locale: locale) == nil { return false }
            return true
        }.sorted { a, b in
            if a.pageNumber != b.pageNumber { return a.pageNumber < b.pageNumber }
            if a.bounds.y != b.bounds.y { return a.bounds.y < b.bounds.y }
            if a.bounds.x != b.bounds.x { return a.bounds.x < b.bounds.x }
            return a.comment.commentID.uuidString < b.comment.commentID.uuidString
        }
    }
    /// Exact, bounded PDF date profile; never invent a time zone or discard a
    /// present but unsupported date. Both owners independently observe stored
    /// dates; modification dates also agree with PDFKit's date property.
    static func date(_ string: String?) throws -> Date? {
        guard let string else { return nil }
        guard string.utf8.count == 17, string.hasPrefix("D:"), string.hasSuffix("Z"),
              string.dropFirst(2).dropLast().utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw OperationError(code: .unsupportedContent)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0); formatter.dateFormat = "'D:'yyyyMMddHHmmss'Z'"; formatter.isLenient = false
        guard let date = formatter.date(from: string), formatter.string(from: date) == string else { throw OperationError(code: .unsupportedContent) }
        return date
    }
    static func number(_ value: Double) -> String {
        if value == 0 { return "0" }
        let text = String(value)
        return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
    }
    static func quote(_ text: String) -> String {
        var result = "\""
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 34: result += "\\\""
            case 92: result += "\\\\"
            case 8: result += "\\b"
            case 9: result += "\\t"
            case 10: result += "\\n"
            case 12: result += "\\f"
            case 13: result += "\\r"
            case 0..<32: result += String(format: "\\u%04x", scalar.value)
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result + "\""
    }
    static func jsonLines(_ list: ReviewCommentListResult) throws -> Data {
        var data = Data("{\"schema\":\"ldupdf.review.comments\",\"version\":1}\n".utf8)
        for entry in list.entries {
            let c = entry.comment, r = entry.bounds
            var line = "{\"anchor\":{\"height\":" + number(r.height)
            line += ",\"width\":" + number(r.width) + ",\"x\":" + number(r.x) + ",\"y\":" + number(r.y) + "}"
            line += ",\"annotationID\":" + quote(c.annotationID.uuidString.lowercased())
            line += ",\"author\":" + (c.author.map(quote) ?? "null")
            line += ",\"commentID\":" + quote(c.commentID.uuidString.lowercased())
            line += ",\"hidden\":" + (entry.visibility == .hidden ? "true" : "false")
            line += ",\"page\":" + String(entry.pageNumber)
            line += ",\"parentCommentID\":" + (c.parentCommentID.map { quote($0.uuidString.lowercased()) } ?? "null")
            line += ",\"text\":" + quote(c.text) + "}\n"
            data.append(contentsOf: line.utf8)
            guard data.count <= maximumArtifactBytes else { throw OperationError(code: .resourceLimit) }
        }
        return data
    }
    static func noteLines(_ list: ReviewCommentListResult) -> [String] {
        var lines = ["LDUPdf review notes"]
        for entry in list.entries {
            let c = entry.comment, r = entry.bounds
            lines += ["Comment: " + c.commentID.uuidString.lowercased(), "Page: " + String(entry.pageNumber),
                c.author.map { "Author: " + $0 } ?? "Author: (not supplied)", "Anchor: [" + [r.x, r.y, r.width, r.height].map(number).joined(separator: ", ") + "]"]
            if let parent = c.parentCommentID { lines.append("Parent: " + parent.uuidString.lowercased()) }
            lines += c.text.components(separatedBy: "\n")
        }
        return lines
    }
}

// Reuse the existing closed ReviewComment decoder; close PDFRect locally
// without changing its persistence grammar.
extension ReviewCommentListEntry {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["comment", "pageNumber", "bounds", "visibility"])
        try WorkerTransportCodec.refuseNulls(c)
        comment = try c.value(ReviewComment.self, "comment")
        let r = try c.nestedContainer(keyedBy: FoundationValueKey.self, forKey: .init("bounds"))
        try FoundationValueAdmission.refuseUnknownKeys(r, allowed: ["x", "y", "width", "height"]); try WorkerTransportCodec.refuseNulls(r)
        bounds = try PDFRect(x: r.value(Double.self, "x"), y: r.value(Double.self, "y"), width: r.value(Double.self, "width"), height: r.value(Double.self, "height"))
        pageNumber = try c.value(Int.self, "pageNumber"); visibility = try c.value(ReviewVisibility.self, "visibility")
        try ReviewAdmission.rect(bounds)
    }
}
extension ReviewCommentListResult {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["sessionID", "revisionID", "entries"])
        try WorkerTransportCodec.refuseNulls(c)
        sessionID = SessionID(rawValue: try c.value(FoundationUUIDPayload.self, "sessionID").rawValue)
        revisionID = RevisionID(rawValue: try c.value(FoundationUUIDPayload.self, "revisionID").rawValue)
        entries = try c.value([ReviewCommentListEntry].self, "entries")
        guard entries.count <= 4096 else { throw OperationError(code: .resourceLimit) }
    }
}
