import Foundation

// T047 metadata only. These values neither observe a live store nor grant file
// access, execute PDF work, commit revisions or publish outputs. Raw carriers
// must be validated just like decoded values at every consuming boundary.
nonisolated enum PageOperationLimits {
    static let maximumPages = 10_000
    static let maximumSources = 8
    static let maximumGroups = 1_000
    static let maximumBounds = 10_000
}

nonisolated struct PageSelection: Codable, Sendable, Equatable {
    let source: OperationSourceBinding
    let range: OrderedPageRange

    func validate() throws(OperationError) { try PageValueAdmission.pages(range.pageIDs, nonempty: true, unique: false) }
    func validate(in snapshot: PageMappingSource) throws(OperationError) {
        try validate(); try snapshot.validate()
        guard source == snapshot.binding else { throw OperationError(code: .revisionConflict) }
        let members = Set(snapshot.pageIDs)
        guard range.pageIDs.allSatisfy({ members.contains($0) }) else { throw OperationError(code: .revisionConflict) }
    }
}

/// Literal ordered intent. Membership, destination upper bounds, complete
/// permutations and operation-specific PDF fidelity belong to T048. Reorder
/// and replacement targets must already have unique IDs; copy sources may repeat.
nonisolated enum PageCommand: Codable, Sendable, Equatable {
    case reorder(selection: PageSelection)
    case insert(sources: [PageSelection], at: Int)
    case replace(selection: PageSelection, sources: [PageSelection])
    case extract(selection: PageSelection)
    case split(groups: [PageSelection])
    case rotate(selection: PageSelection, degrees: Int)
    case crop(selection: PageSelection, cropBox: PDFRect)
    case delete(selection: PageSelection)
    case resize(selection: PageSelection, mediaBox: PDFRect)
    case merge(sources: [PageSelection])
    case move(source: PageSelection, destination: OperationSourceBinding, at: Int)

    var selections: [PageSelection] {
        switch self {
        case .reorder(let s), .extract(let s), .rotate(let s, _), .crop(let s, _), .delete(let s), .resize(let s, _): [s]
        case .insert(let sources, _), .merge(let sources): sources
        case .replace(let s, let sources): [s] + sources
        case .split(let groups): groups
        case .move(let s, _, _): [s]
        }
    }

    func validate() throws(OperationError) {
        let values = selections
        let limit: Int
        switch self {
        case .split: limit = PageOperationLimits.maximumGroups
        case .replace: limit = PageOperationLimits.maximumSources + 1
        default: limit = PageOperationLimits.maximumSources
        }
        guard values.count <= limit else { throw OperationError(code: .resourceLimit) }
        guard !values.isEmpty else { throw OperationError(code: .unsupportedContent) }
        var count = 0
        for value in values {
            try value.validate()
            try PageValueAdmission.add(value.range.pageIDs.count, to: &count, limit: PageOperationLimits.maximumPages)
        }
        switch self {
        case .insert(_, let at), .move(_, _, let at):
            guard (0...PageOperationLimits.maximumPages).contains(at) else { throw OperationError(code: .unsupportedContent) }
        case .reorder(let selection):
            try PageValueAdmission.pages(selection.range.pageIDs, nonempty: true)
        case .replace(let selection, let sources):
            guard !sources.isEmpty else { throw OperationError(code: .unsupportedContent) }
            try PageValueAdmission.pages(selection.range.pageIDs, nonempty: true)
        case .rotate(_, let degrees):
            guard [90, 180, 270].contains(degrees) else { throw OperationError(code: .unsupportedContent) }
        case .crop(_, let rect), .resize(_, let rect): try PageValueAdmission.rect(rect)
        default: break
        }
    }

    func validate(primary: OperationSourceBinding, bindings: Set<OperationSourceBinding>) throws(OperationError) {
        try validate()
        guard selections.allSatisfy({ bindings.contains($0.source) }) else { throw OperationError(code: .revisionConflict) }
        switch self {
        case .insert, .merge: break
        case .split(let groups):
            guard groups.allSatisfy({ $0.source == primary }) else { throw OperationError(code: .revisionConflict) }
        case .move(let source, let destination, _):
            guard source.source == primary, destination.sessionID != primary.sessionID,
                  bindings.contains(destination) else { throw OperationError(code: .revisionConflict) }
        default:
            guard selections.first?.source == primary else { throw OperationError(code: .revisionConflict) }
        }
    }
}

/// Declared semantic provenance, never filesystem authority or a freshness proof.
/// A selected list may repeat; the containing manifest may not.
nonisolated struct PageMappingSource: Codable, Sendable, Equatable {
    let binding: OperationSourceBinding
    let identity: SourceIdentity
    let pageIDs: [PageID]
    let selectedPageIDs: [PageID]?

    func validate() throws(OperationError) {
        try PageValueAdmission.identity(identity)
        try PageValueAdmission.pages(pageIDs, nonempty: true)
        if let selectedPageIDs {
            try PageValueAdmission.pages(selectedPageIDs, nonempty: true, unique: false)
            let members = Set(pageIDs)
            guard selectedPageIDs.allSatisfy({ members.contains($0) }) else { throw OperationError(code: .revisionConflict) }
        }
    }
}

nonisolated struct PageMappingDestination: Codable, Sendable, Equatable {
    let sessionID: SessionID
    let baseRevisionID: RevisionID
    let newRevisionID: RevisionID
    func validate() throws(OperationError) {
        guard baseRevisionID != newRevisionID else { throw OperationError(code: .revisionConflict) }
    }
}

nonisolated enum PageMappingKind: String, Codable, Sendable { case retained, inserted, replaced }
nonisolated struct PageMappingRow: Codable, Sendable, Equatable {
    let kind: PageMappingKind
    let source: OperationSourceBinding
    let sourceHash: String
    let sourcePageID: PageID
    /// Zero-based source manifest ordinal, used only by retained rows.
    let sourceOrdinal: Int?
    /// Zero-based occurrence in this source's explicit selectedPageIDs.
    let selectionIndex: Int?
    let destinationPageID: PageID

    func validate() throws(OperationError) {
        try FoundationValueAdmission.hash(sourceHash)
        switch kind {
        case .retained:
            guard let sourceOrdinal, (0..<PageOperationLimits.maximumPages).contains(sourceOrdinal),
                  selectionIndex == nil, sourcePageID == destinationPageID else {
                throw OperationError(code: .revisionConflict)
            }
        case .inserted, .replaced:
            guard let selectionIndex, (0..<PageOperationLimits.maximumPages).contains(selectionIndex),
                  sourceOrdinal == nil, sourcePageID != destinationPageID else { throw OperationError(code: .revisionConflict) }
        }
    }
}

/// One output's ordered provenance, including each repeated source occurrence.
/// It describes declared facts; T048 must independently produce and verify them.
nonisolated struct PageMapping: Codable, Sendable, Equatable {
    let sources: [PageMappingSource]
    let destination: PageMappingDestination
    let orderedDestinationPageIDs: [PageID]
    let rows: [PageMappingRow]

    func validate() throws(OperationError) {
        try destination.validate()
        guard !sources.isEmpty else { throw OperationError(code: .unsupportedContent) }
        guard sources.count <= PageOperationLimits.maximumSources, rows.count <= PageOperationLimits.maximumPages else {
            throw OperationError(code: .resourceLimit)
        }
        try PageValueAdmission.pages(orderedDestinationPageIDs)
        guard rows.map(\.destinationPageID) == orderedDestinationPageIDs else { throw OperationError(code: .revisionConflict) }
        var catalog: [OperationSourceBinding: PageMappingSource] = [:]
        var sessions = Set<SessionID>(), allSourcePages = Set<PageID>()
        var sourceMembers: [OperationSourceBinding: Set<PageID>] = [:]
        var total = 0
        for source in sources {
            try source.validate()
            try PageValueAdmission.add(source.pageIDs.count + (source.selectedPageIDs?.count ?? 0), to: &total,
                                       limit: PageOperationLimits.maximumPages)
            guard sessions.insert(source.binding.sessionID).inserted else { throw OperationError(code: .revisionConflict) }
            guard source.binding.sessionID != destination.sessionID || source.binding.revisionID == destination.baseRevisionID else {
                throw OperationError(code: .revisionConflict)
            }
            catalog[source.binding] = source
            sourceMembers[source.binding] = Set(source.pageIDs)
            allSourcePages.formUnion(source.pageIDs)
        }
        let primary = OperationSourceBinding(sessionID: destination.sessionID, revisionID: destination.baseRevisionID)
        guard !sources.contains(where: { $0.binding.revisionID == destination.newRevisionID }) else {
            throw OperationError(code: .revisionConflict)
        }
        var nextOccurrence: [OperationSourceBinding: Int] = [:]
        for row in rows {
            try row.validate()
            guard let source = catalog[row.source], source.identity.contentHash == row.sourceHash,
                  sourceMembers[row.source]?.contains(row.sourcePageID) == true else {
                throw OperationError(code: .revisionConflict)
            }
            switch row.kind {
            case .retained:
                guard row.source == primary, let ordinal = row.sourceOrdinal, ordinal < source.pageIDs.count,
                      source.pageIDs[ordinal] == row.sourcePageID else { throw OperationError(code: .revisionConflict) }
            case .inserted, .replaced:
                let index = nextOccurrence[row.source, default: 0]
                guard let selected = source.selectedPageIDs, let selectionIndex = row.selectionIndex,
                      selectionIndex == index, index < selected.count, selected[index] == row.sourcePageID,
                      !allSourcePages.contains(row.destinationPageID) else { throw OperationError(code: .revisionConflict) }
                nextOccurrence[row.source] = index + 1
            }
        }
        for source in sources {
            guard nextOccurrence[source.binding, default: 0] == (source.selectedPageIDs?.count ?? 0) else {
                throw OperationError(code: .revisionConflict)
            }
        }
    }

    func validate(sources expectedSources: [PageMappingSource]) throws(OperationError) {
        try validate()
        guard sources == expectedSources else { throw OperationError(code: .revisionConflict) }
    }

    func validate(sessionID: SessionID, delta: EditDelta) throws(OperationError) {
        try validate(); try PageValueAdmission.delta(delta)
        guard destination.sessionID == sessionID, destination.baseRevisionID == delta.baseRevisionID,
              destination.newRevisionID == delta.newRevisionID else { throw OperationError(code: .revisionConflict) }
        let copied = Set(rows.filter { $0.kind != .retained }.map(\.destinationPageID))
        let oldPages = sources.first { $0.binding.sessionID == destination.sessionID }?.pageIDs ?? []
        let removed = Set(oldPages).subtracting(orderedDestinationPageIDs)
        let affected = Set(delta.affectedPageIDs)
        let available = Set(sources.flatMap(\.pageIDs)).union(orderedDestinationPageIDs)
        guard removed.union(copied).isSubset(of: affected), affected.isSubset(of: available) else {
            throw OperationError(code: .revisionConflict)
        }
    }

    /// Value-only identity allocation. No PDF insertion/replacement or revision
    /// commit happens here. The caller includes every other source ID in excluding.
    static func freshCopyRows(from source: PageMappingSource, kind: PageMappingKind, excluding: Set<PageID>)
        throws(OperationError) -> [PageMappingRow] {
        try source.validate()
        guard kind != .retained, let selected = source.selectedPageIDs else { throw OperationError(code: .unsupportedContent) }
        guard excluding.count <= PageOperationLimits.maximumPages else { throw OperationError(code: .resourceLimit) }
        var used = excluding.union(source.pageIDs)
        var rows: [PageMappingRow] = []
        rows.reserveCapacity(selected.count)
        for (index, page) in selected.enumerated() {
            var fresh: PageID?
            for _ in 0..<16 {
                let id = PageID(rawValue: UUID())
                if used.insert(id).inserted { fresh = id; break }
            }
            guard let fresh else { throw OperationError(code: .resourceLimit) }
            rows.append(.init(kind: kind, source: source.binding, sourceHash: source.identity.contentHash,
                              sourcePageID: page, sourceOrdinal: nil, selectionIndex: index, destinationPageID: fresh))
        }
        return rows
    }
}

nonisolated enum MultiDocumentTransactionOutcome: String, Codable, Sendable { case committed, noChange, cancelled, failed }
nonisolated struct MultiDocumentRevisionChange: Codable, Sendable, Equatable {
    let sessionID: SessionID
    let sourceIdentity: SourceIdentity
    let baseRevisionID: RevisionID
    let newRevisionID: RevisionID?
    let undoRevisionID: RevisionID?
    let delta: EditDelta?
    let beforePageIDs: [PageID]
    let afterPageIDs: [PageID]

    func validate() throws(OperationError) {
        try PageValueAdmission.identity(sourceIdentity)
        try PageValueAdmission.pages(beforePageIDs, nonempty: true)
        try PageValueAdmission.pages(afterPageIDs)
        if let delta {
            try PageValueAdmission.delta(delta)
            guard delta.baseRevisionID == baseRevisionID, delta.newRevisionID == newRevisionID,
                  delta.undoRevisionID == undoRevisionID else { throw OperationError(code: .revisionConflict) }
            let members = Set(beforePageIDs).union(afterPageIDs)
            guard Set(delta.affectedPageIDs).isSubset(of: members) else { throw OperationError(code: .revisionConflict) }
        } else {
            guard newRevisionID == nil, undoRevisionID == nil, beforePageIDs == afterPageIDs else {
                throw OperationError(code: .revisionConflict)
            }
        }
    }
}

nonisolated struct MovedPageOccurrence: Codable, Sendable, Equatable {
    let source: OperationSourceBinding
    let sourcePageID: PageID
    let selectionIndex: Int
    let destinationSessionID: SessionID
    let destinationPageID: PageID

    func validate() throws(OperationError) {
        guard (0..<PageOperationLimits.maximumPages).contains(selectionIndex),
              source.sessionID != destinationSessionID, sourcePageID != destinationPageID else {
            throw OperationError(code: .revisionConflict)
        }
    }
}

/// A consistent description of a JOINT PRIVATE revision outcome. No atomic
/// commit, rollback, publication ledger, store mutation or filesystem API.
nonisolated struct MultiDocumentRevisionTransaction: Codable, Sendable, Equatable {
    let transactionID: UUID
    let outcome: MultiDocumentTransactionOutcome
    let committedSessionIDs: [SessionID]
    let movedOccurrences: [MovedPageOccurrence]
    let documents: [MultiDocumentRevisionChange]
    let failureCode: OperationErrorCode?

    func validate() throws(OperationError) {
        guard (2...PageOperationLimits.maximumSources).contains(documents.count),
              committedSessionIDs.count <= PageOperationLimits.maximumSources,
              movedOccurrences.count <= PageOperationLimits.maximumPages else { throw OperationError(code: .unsupportedContent) }
        var catalog: [SessionID: MultiDocumentRevisionChange] = [:]
        var before = Set<PageID>(), after = Set<PageID>()
        var total = 0
        for document in documents {
            try document.validate()
            try PageValueAdmission.add(document.beforePageIDs.count + document.afterPageIDs.count, to: &total,
                                       limit: PageOperationLimits.maximumPages)
            guard catalog.updateValue(document, forKey: document.sessionID) == nil,
                  before.isDisjoint(with: document.beforePageIDs), after.isDisjoint(with: document.afterPageIDs) else {
                throw OperationError(code: .revisionConflict)
            }
            before.formUnion(document.beforePageIDs); after.formUnion(document.afterPageIDs)
        }
        guard (outcome == .failed) == (failureCode != nil), failureCode != .cancelled else {
            throw OperationError(code: .unsupportedContent)
        }
        if outcome != .committed {
            guard committedSessionIDs.isEmpty, movedOccurrences.isEmpty,
                  documents.allSatisfy({ $0.delta == nil && $0.newRevisionID == nil && $0.undoRevisionID == nil &&
                      $0.beforePageIDs == $0.afterPageIDs }) else { throw OperationError(code: .revisionConflict) }
            return
        }
        let newIDs = documents.compactMap(\.newRevisionID)
        guard committedSessionIDs == documents.map(\.sessionID), !movedOccurrences.isEmpty,
              documents.allSatisfy({ $0.delta != nil }), Set(newIDs).count == documents.count,
              Set(newIDs).isDisjoint(with: documents.map(\.baseRevisionID)) else {
            throw OperationError(code: .revisionConflict)
        }
        try validateMoves(catalog: catalog, originalIDs: before)
    }

    private func validateMoves(catalog: [SessionID: MultiDocumentRevisionChange], originalIDs: Set<PageID>) throws(OperationError) {
        var removed: [SessionID: Set<PageID>] = [:], added: [SessionID: [PageID]] = [:]
        var next: [OperationSourceBinding: Int] = [:], fresh = Set<PageID>()
        var members: [SessionID: Set<PageID>] = [:]
        for document in documents { members[document.sessionID] = Set(document.beforePageIDs) }
        for move in movedOccurrences {
            try move.validate()
            guard let source = catalog[move.source.sessionID], source.baseRevisionID == move.source.revisionID,
                  members[move.source.sessionID]?.contains(move.sourcePageID) == true,
                  catalog[move.destinationSessionID] != nil, move.selectionIndex == next[move.source, default: 0],
                  !originalIDs.contains(move.destinationPageID), fresh.insert(move.destinationPageID).inserted else {
                throw OperationError(code: .revisionConflict)
            }
            next[move.source, default: 0] += 1
            removed[move.source.sessionID, default: []].insert(move.sourcePageID)
            added[move.destinationSessionID, default: []].append(move.destinationPageID)
        }
        for document in documents {
            let removals = removed[document.sessionID, default: []], additions = added[document.sessionID, default: []]
            let additionSet = Set(additions)
            guard !removals.isEmpty || !additions.isEmpty,
                  document.afterPageIDs.filter({ !additionSet.contains($0) }) == document.beforePageIDs.filter({ !removals.contains($0) }),
                  document.afterPageIDs.filter({ additionSet.contains($0) }) == additions,
                  Set(document.delta?.affectedPageIDs ?? []) == removals.union(additions) else {
                throw OperationError(code: .revisionConflict)
            }
        }
    }

    /// Expected sources must come from trusted current observations. Equality
    /// checks semantic identity/revision/order only, never opens or grants a file.
    func validate(sources expectedSources: [PageMappingSource]) throws(OperationError) {
        try validate()
        guard expectedSources.count == documents.count else { throw OperationError(code: .revisionConflict) }
        for (document, source) in zip(documents, expectedSources) {
            try source.validate()
            guard document.sessionID == source.binding.sessionID, document.baseRevisionID == source.binding.revisionID,
                  document.sourceIdentity == source.identity, document.beforePageIDs == source.pageIDs else {
                throw OperationError(code: .revisionConflict)
            }
        }
    }

    func validate(sessionID: SessionID, delta: EditDelta) throws(OperationError) {
        try validate(); try PageValueAdmission.delta(delta)
        guard outcome == .committed, let document = documents.first(where: { $0.sessionID == sessionID }),
              document.delta == delta else { throw OperationError(code: .revisionConflict) }
    }
}

nonisolated enum CompareAlignment: String, Codable, Sendable { case pageTextRenderHeuristic }
/// Closed, explicit disclosures. Consumers present these labels, never imply
/// semantic equivalence, universal rendering coverage or guaranteed alignment.
nonisolated enum CompareLimitation: String, Codable, Sendable, CaseIterable {
    case heuristicAlignment, textExtractionCoverage, appearanceSampling, noSemanticInference
}
nonisolated enum CompareDifferenceKind: String, Codable, Sendable { case unchanged, changed, inserted, deleted }
nonisolated struct ComparePage: Codable, Sendable, Equatable {
    let pageID: PageID
    let geometry: PageGeometry
    func validate() throws(OperationError) {
        guard try geometry.validated() == geometry else { throw OperationError(code: .unsupportedContent) }
    }
}
nonisolated struct CompareSource: Codable, Sendable, Equatable {
    let binding: OperationSourceBinding
    let identity: SourceIdentity
    let pages: [ComparePage]
    func validate() throws(OperationError) {
        try PageValueAdmission.identity(identity)
        try PageValueAdmission.pages(pages.map(\.pageID), nonempty: true)
        for page in pages { try page.validate() }
    }
}

/// Bounds use each page's unrotated PDF user space and must fit its crop box.
/// Nil sides represent inserted/deleted pages, never a positional zip.
nonisolated struct ComparePageAlignment: Codable, Sendable, Equatable {
    let kind: CompareDifferenceKind
    let leftPageID: PageID?
    let rightPageID: PageID?
    let leftBounds: [PDFRect]
    let rightBounds: [PDFRect]

    func validate() throws(OperationError) {
        guard leftBounds.count <= PageOperationLimits.maximumBounds, rightBounds.count <= PageOperationLimits.maximumBounds else {
            throw OperationError(code: .resourceLimit)
        }
        switch kind {
        case .unchanged:
            guard leftPageID != nil, rightPageID != nil, leftBounds.isEmpty, rightBounds.isEmpty else {
                throw OperationError(code: .unsupportedContent)
            }
        case .changed:
            guard leftPageID != nil, rightPageID != nil else { throw OperationError(code: .unsupportedContent) }
        case .inserted:
            guard leftPageID == nil, rightPageID != nil, leftBounds.isEmpty else { throw OperationError(code: .unsupportedContent) }
        case .deleted:
            guard leftPageID != nil, rightPageID == nil, rightBounds.isEmpty else { throw OperationError(code: .unsupportedContent) }
        }
        for rect in leftBounds { try PageValueAdmission.rect(rect) }
        for rect in rightBounds { try PageValueAdmission.rect(rect) }
    }
}

/// Immutable observations of BOTH exact sources. There is no delta, history,
/// dirty flag or output receipt. Consistency is not independently measured PDF
/// correctness; T049 must supply actual observations and bounded heuristics.
nonisolated struct CompareResult: Codable, Sendable, Equatable {
    let left: CompareSource
    let right: CompareSource
    let alignment: CompareAlignment
    let limitations: [CompareLimitation]
    let pages: [ComparePageAlignment]

    func validate() throws(OperationError) {
        try left.validate(); try right.validate()
        guard pages.count <= PageOperationLimits.maximumPages * 2 else { throw OperationError(code: .resourceLimit) }
        guard Set(limitations) == Set(CompareLimitation.allCases), limitations.count == CompareLimitation.allCases.count else {
            throw OperationError(code: .unsupportedContent)
        }
        if left.binding.sessionID == right.binding.sessionID {
            guard left.binding == right.binding, left == right else { throw OperationError(code: .revisionConflict) }
        }
        var leftIndex = 0, rightIndex = 0, boundsCount = 0
        for page in pages {
            try page.validate()
            if page.kind == .unchanged {
                guard leftIndex < left.pages.count, rightIndex < right.pages.count,
                      left.pages[leftIndex].geometry == right.pages[rightIndex].geometry else {
                    throw OperationError(code: .revisionConflict)
                }
            }
            try PageValueAdmission.add(page.leftBounds.count + page.rightBounds.count, to: &boundsCount,
                                       limit: PageOperationLimits.maximumBounds)
            if let id = page.leftPageID {
                guard leftIndex < left.pages.count, left.pages[leftIndex].pageID == id else {
                    throw OperationError(code: .revisionConflict)
                }
                try Self.bounds(page.leftBounds, in: left.pages[leftIndex].geometry.cropBox)
                leftIndex += 1
            }
            if let id = page.rightPageID {
                guard rightIndex < right.pages.count, right.pages[rightIndex].pageID == id else {
                    throw OperationError(code: .revisionConflict)
                }
                try Self.bounds(page.rightBounds, in: right.pages[rightIndex].geometry.cropBox)
                rightIndex += 1
            }
        }
        guard leftIndex == left.pages.count, rightIndex == right.pages.count else { throw OperationError(code: .revisionConflict) }
    }

    private static func bounds(_ bounds: [PDFRect], in crop: PDFRect) throws(OperationError) {
        for rect in bounds {
            guard rect.x >= crop.x, rect.y >= crop.y, rect.x + rect.width <= crop.x + crop.width,
                  rect.y + rect.height <= crop.y + crop.height else { throw OperationError(code: .unsupportedContent) }
        }
    }

    func validate(left expectedLeft: CompareSource, right expectedRight: CompareSource) throws(OperationError) {
        try validate(); try expectedLeft.validate(); try expectedRight.validate()
        guard left == expectedLeft, right == expectedRight else { throw OperationError(code: .revisionConflict) }
    }

    func validate(for request: OperationRequest) throws(OperationError) {
        try request.validate(); try validate()
        guard case .compare(let l, let r, let mode) = request.command,
              left.binding == l, right.binding == r, alignment == mode else { throw OperationError(code: .revisionConflict) }
        // A request carries revisions, not observed hashes/geometry. Consumers
        // must ALSO compare with trusted observations via validate(left:right:).
    }
}

/// Small admission helpers specific to these models, not a file/JSON framework.
nonisolated enum PageValueAdmission {
    static func pages(_ ids: [PageID], nonempty: Bool = false, unique: Bool = true) throws(OperationError) {
        guard ids.count <= PageOperationLimits.maximumPages else { throw OperationError(code: .resourceLimit) }
        guard (!nonempty || !ids.isEmpty), (!unique || Set(ids).count == ids.count) else {
            throw OperationError(code: .unsupportedContent)
        }
    }
    static func identity(_ identity: SourceIdentity) throws(OperationError) {
        guard identity.resourceIdentifier.count <= 1024 else { throw OperationError(code: .resourceLimit) }
        try identity.validate()
    }
    static func delta(_ delta: EditDelta) throws(OperationError) {
        guard delta.affectedPageIDs.count <= PageOperationLimits.maximumPages,
              delta.affectedResourceIDs.count <= PageOperationLimits.maximumPages,
              delta.warnings.count <= 64 else { throw OperationError(code: .resourceLimit) }
        try delta.validate()
    }
    static func rect(_ rect: PDFRect) throws(OperationError) {
        guard rect.x.isFinite, rect.y.isFinite, rect.width.isFinite, rect.height.isFinite,
              rect.width > 0, rect.height > 0, (rect.x + rect.width).isFinite, (rect.y + rect.height).isFinite else {
            throw OperationError(code: .unsupportedContent)
        }
    }
    static func add(_ count: Int, to total: inout Int, limit: Int) throws(OperationError) {
        guard count <= limit - total else { throw OperationError(code: .resourceLimit) }
        total += count
    }
}
