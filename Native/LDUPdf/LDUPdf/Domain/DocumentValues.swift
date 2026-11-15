import Foundation

nonisolated struct SessionID: Codable, Sendable, Hashable {
    let rawValue: UUID
}

nonisolated struct RevisionID: Codable, Sendable, Hashable {
    let rawValue: UUID
}

nonisolated struct PageID: Codable, Sendable, Hashable {
    let rawValue: UUID
}

// Initializers and direct Codable round trips carry raw values. Validate before admission.
private nonisolated enum DocumentValueLimits {
    static let pageCount = 100_000
    static let selectionQuadCount = 10_000
    static let selectionStringBytes = 65_536
}
nonisolated struct PDFPoint: Codable, Sendable, Equatable {
    let x: Double
    let y: Double
}

nonisolated struct PDFRect: Codable, Sendable, Equatable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double
}

/// PDF user-space points, lower-left origin, before page rotation.
nonisolated struct PDFQuad: Codable, Sendable, Equatable {
    let lowerLeft: PDFPoint
    let lowerRight: PDFPoint
    let upperRight: PDFPoint
    let upperLeft: PDFPoint
}

nonisolated struct PageGeometry: Codable, Sendable, Equatable {
    let mediaBox: PDFRect
    let cropBox: PDFRect
    let rotationDegrees: Int

    func validated() throws(OperationError) -> PageGeometry {
        for box in [mediaBox, cropBox] {
            guard box.x.isFinite, box.y.isFinite,
                  box.width.isFinite, box.height.isFinite,
                  box.width > 0, box.height > 0,
                  (box.x + box.width).isFinite, (box.y + box.height).isFinite else {
                throw OperationError(code: .unsupportedContent)
            }
        }
        guard rotationDegrees % 90 == 0 else { throw OperationError(code: .unsupportedContent) }
        let remainder = rotationDegrees % 360
        return PageGeometry(mediaBox: mediaBox, cropBox: cropBox,
                            rotationDegrees: remainder < 0 ? remainder + 360 : remainder)
    }
}

/// A manifest has unique page identities; an ordered range may repeat them.
nonisolated struct PageManifest: Codable, Sendable, Equatable {
    let pageIDs: [PageID]

    func validated() throws(OperationError) -> PageManifest {
        guard pageIDs.count <= DocumentValueLimits.pageCount else { throw OperationError(code: .resourceLimit) }
        guard Set(pageIDs).count == pageIDs.count else { throw OperationError(code: .unsupportedContent) }
        return self
    }

    /// Requires a complete permutation, retaining every original PageID.
    func reordered(to orderedPageIDs: [PageID]) throws(OperationError) -> PageManifest {
        _ = try validated()
        guard orderedPageIDs.count == pageIDs.count,
              Set(orderedPageIDs).count == pageIDs.count,
              Set(orderedPageIDs) == Set(pageIDs) else { throw OperationError(code: .revisionConflict) }
        return PageManifest(pageIDs: orderedPageIDs)
    }

    /// Zero-based insertion. Each occurrence gets a fresh ID, including duplicates.
    func insertingCopies(of range: OrderedPageRange, at index: Int)
        throws(OperationError) -> PageInsertion {
        _ = try range.validated(in: self)
        guard index >= 0, index <= pageIDs.count else { throw OperationError(code: .unsupportedContent) }
        guard range.pageIDs.count <= DocumentValueLimits.pageCount - pageIDs.count else {
            throw OperationError(code: .resourceLimit)
        }
        var usedIDs = Set(pageIDs)
        var copies: [PageCopyIdentity] = []
        copies.reserveCapacity(range.pageIDs.count)
        for sourcePageID in range.pageIDs {
            let freshID = try Self.freshPageID(excluding: &usedIDs)
            copies.append(PageCopyIdentity(sourcePageID: sourcePageID, insertedPageID: freshID))
        }
        var result = pageIDs
        result.insert(contentsOf: copies.map(\.insertedPageID), at: index)
        return PageInsertion(manifest: PageManifest(pageIDs: result), copies: copies)
    }

    private static func freshPageID(excluding usedIDs: inout Set<PageID>) throws(OperationError) -> PageID {
        for _ in 0..<16 {
            let candidate = PageID(rawValue: UUID())
            if usedIDs.insert(candidate).inserted { return candidate }
        }
        throw OperationError(code: .resourceLimit)
    }
}

nonisolated struct PageCopyIdentity: Codable, Sendable, Equatable {
    let sourcePageID: PageID
    let insertedPageID: PageID
}

nonisolated struct PageInsertion: Codable, Sendable, Equatable {
    let manifest: PageManifest
    let copies: [PageCopyIdentity]
}

nonisolated struct OrderedPageRange: Codable, Sendable, Equatable {
    let pageIDs: [PageID]

    func validated(in manifest: PageManifest) throws(OperationError) -> OrderedPageRange {
        try validatePayload()
        _ = try manifest.validated()
        let members = Set(manifest.pageIDs)
        guard pageIDs.allSatisfy({ members.contains($0) }) else { throw OperationError(code: .revisionConflict) }
        return self
    }

    func validatePayload() throws(OperationError) {
        guard !pageIDs.isEmpty else { throw OperationError(code: .unsupportedContent) }
        guard pageIDs.count <= DocumentValueLimits.pageCount else { throw OperationError(code: .resourceLimit) }
    }
}

nonisolated struct PageContentIdentity: Codable, Sendable, Equatable {
    let pageID: PageID
    let contentFingerprint: String
}

nonisolated struct SelectionContext: Codable, Sendable, Equatable {
    let sessionID: SessionID
    let revisionID: RevisionID
    let pages: [PageContentIdentity]
}

/// The locator is a revision-local value, never an SDK object or pointer.
nonisolated struct SelectionToken: Codable, Sendable, Equatable {
    let sessionID: SessionID
    let revisionID: RevisionID
    let pageID: PageID
    let engineObjectLocator: String
    let boundingQuads: [PDFQuad]
    let contentFingerprint: String

    func validate(in context: SelectionContext) throws(OperationError) {
        guard sessionID == context.sessionID, revisionID == context.revisionID else {
            throw OperationError(code: .revisionConflict)
        }
        try validatePayload()
        guard context.pages.count <= DocumentValueLimits.pageCount else { throw OperationError(code: .resourceLimit) }
        var pageIDs = Set<PageID>()
        var matched = false
        for page in context.pages {
            guard pageIDs.insert(page.pageID).inserted else { throw OperationError(code: .revisionConflict) }
            if page.pageID == pageID {
                guard page.contentFingerprint.utf8.prefix(DocumentValueLimits.selectionStringBytes + 1).count
                    <= DocumentValueLimits.selectionStringBytes else { throw OperationError(code: .resourceLimit) }
                guard page.contentFingerprint.utf8.elementsEqual(contentFingerprint.utf8) else {
                    throw OperationError(code: .revisionConflict)
                }
                matched = true
            }
        }
        guard matched else { throw OperationError(code: .revisionConflict) }
    }

    /// Context-free only: live membership and freshness require validate(in:).
    func validatePayload() throws(OperationError) {
        guard boundingQuads.count <= DocumentValueLimits.selectionQuadCount,
              engineObjectLocator.utf8.prefix(DocumentValueLimits.selectionStringBytes + 1).count
                <= DocumentValueLimits.selectionStringBytes,
              contentFingerprint.utf8.prefix(DocumentValueLimits.selectionStringBytes + 1).count
                <= DocumentValueLimits.selectionStringBytes else { throw OperationError(code: .resourceLimit) }
        for quad in boundingQuads {
            for point in [quad.lowerLeft, quad.lowerRight, quad.upperRight, quad.upperLeft] {
                guard point.x.isFinite, point.y.isFinite else { throw OperationError(code: .unsupportedContent) }
            }
        }
    }
}
