import Foundation
import Testing
@testable import LDUPdf

/// Authored before T047 production candidates. All native checks are UNRUN in
/// this source lane. Synthetic provenance proves value consistency, not access,
/// current-store freshness, PDF contents, atomic commit or source preservation.
@Suite("T047 immutable page operation values")
nonisolated struct PageOperationValueTests {
    @Test func orderedSelectionPreservesDuplicatesAndChecksExactBindingAndMembership() throws {
        let selection = PageSelection(source: F.b, range: .init(pageIDs: [F.b2, F.b1, F.b2]))
        try selection.validate(in: F.copySource)
        #expect(try F.roundTrip(selection) == selection)
        #expect(selection.range.pageIDs == [F.b2, F.b1, F.b2])
        #expect(throws: OperationError.self) {
            try PageSelection(source: F.a, range: selection.range).validate(in: F.copySource)
        }
        #expect(throws: OperationError.self) {
            try PageSelection(source: F.b, range: .init(pageIDs: [F.a1])).validate(in: F.copySource)
        }
        #expect(throws: OperationError.self) { try PageSelection(source: F.b, range: .init(pageIDs: [])).validate() }
    }

    @Test func commandEnvelopeRequiresExactPrimaryAndAdditionalRevisions() throws {
        let command = PageCommand.insert(sources: [F.selection], at: 1)
        let request = F.request(.pages(command: command), additional: [F.b])
        try request.validate()
        #expect(try F.roundTrip(request) == request)
        for additional in [[], [OperationSourceBinding(sessionID: F.b.sessionID, revisionID: F.a.revisionID)],
                           [F.b, OperationSourceBinding(sessionID: F.b.sessionID, revisionID: F.a.revisionID)]] {
            #expect(throws: OperationError.self) { try F.request(.pages(command: command), additional: additional).validate() }
        }
        let foreign = PageSelection(source: F.b, range: .init(pageIDs: [F.b1]))
        #expect(throws: OperationError.self) {
            try F.request(.pages(command: .delete(selection: foreign)), additional: [F.b]).validate()
        }
        #expect(throws: OperationError.self) { try PageCommand.insert(sources: [F.selection], at: -1).validate() }
        #expect(throws: OperationError.self) { try PageCommand.rotate(selection: F.selection, degrees: 45).validate() }
        #expect(throws: OperationError.self) { try PageCommand.split(groups: []).validate() }
        #expect(throws: OperationError.self) {
            try PageCommand.reorder(selection: .init(source: F.a, range: .init(pageIDs: [F.a1, F.a1]))).validate()
        }
    }

    @Test func mappingRetainsLiteralOrderAndEveryRepeatedOccurrence() throws {
        let mapping = F.mapping()
        try mapping.validate()
        #expect(try F.roundTrip(mapping) == mapping)
        #expect(mapping.rows.map(\.destinationPageID) == [F.a1, F.n1, F.n2, F.n3, F.a2])
        #expect(mapping.rows.compactMap(\.selectionIndex) == [0, 1, 2])
        let result = EditingMutationResult(sessionID: F.a.sessionID, delta: F.delta(F.a, F.an, [F.n1, F.n2, F.n3]),
                                           pageMapping: mapping)
        try result.validate()
        #expect(try F.roundTrip(result) == result)
    }

    @Test func mappingRefusesSourceRevisionHashMembershipOccurrenceOrderAndIdentityMutants() throws {
        let good = F.mapping()
        let row = good.rows[1]
        let badRows: [PageMappingRow] = [
            F.row(row, source: F.a),
            F.row(row, source: .init(sessionID: F.b.sessionID, revisionID: F.a.revisionID)),
            F.row(row, hash: String(repeating: "c", count: 64)),
            F.row(row, page: F.a1), F.row(row, index: 2), F.row(row, destination: F.a2)
        ]
        for bad in badRows {
            var rows = good.rows; rows[1] = bad
            #expect(throws: OperationError.self) { try F.mapping(rows: rows).validate() }
            #expect(throws: (any Error).self) { try F.roundTrip(F.mapping(rows: rows)) }
        }
        var rows = good.rows; rows[3] = F.row(rows[3], destination: F.n1)
        #expect(throws: OperationError.self) { try F.mapping(rows: rows).validate() }
        rows = good.rows; rows.swapAt(1, 2)
        #expect(throws: OperationError.self) { try F.mapping(rows: rows).validate() }
        rows = good.rows; rows[0] = F.row(rows[0], destination: F.n1)
        #expect(throws: OperationError.self) { try F.mapping(rows: rows).validate() }
        #expect(throws: OperationError.self) { try F.mapping(rows: Array(good.rows.dropLast())).validate() }
        let wrong = PageMapping(sources: good.sources, destination: .init(sessionID: F.a.sessionID,
            baseRevisionID: F.b.revisionID, newRevisionID: F.an), orderedDestinationPageIDs: good.orderedDestinationPageIDs, rows: good.rows)
        #expect(throws: OperationError.self) { try wrong.validate() }
        for revision in [F.b.revisionID, F.a.revisionID] {
            let delta = F.delta(F.a, revision, [F.n1, F.n2, F.n3])
            #expect(throws: OperationError.self) {
                try EditingMutationResult(sessionID: F.a.sessionID, delta: delta, pageMapping: good).validate()
            }
        }
    }

    @Test(arguments: [PageMappingKind.inserted, .replaced])
    func copyIdentitiesAreFreshPerOccurrenceAndRetainedIdentitiesStayLiteral(kind: PageMappingKind) throws {
        let first = try PageMapping.freshCopyRows(from: F.copySource, kind: kind, excluding: [F.a1, F.a2])
        let second = try PageMapping.freshCopyRows(from: F.copySource, kind: kind, excluding: Set(first.map(\.destinationPageID)))
        #expect(first.map(\.sourcePageID) == [F.b2, F.b1, F.b2])
        #expect(first.compactMap(\.selectionIndex) == [0, 1, 2])
        #expect(Set(first.map(\.destinationPageID)).count == 3)
        #expect(Set(first.map(\.destinationPageID)).isDisjoint(with: [F.a1, F.a2, F.b1, F.b2]))
        #expect(Set(first.map(\.destinationPageID)).isDisjoint(with: Set(second.map(\.destinationPageID))))
        // Insert retains both original IDs; replace drops A2. Both assign
        // every repeated copy occurrence a fresh destination identity.
        let rows = [F.retained(F.a1, 0)] + first + (kind == .inserted ? [F.retained(F.a2, 1)] : [])
        let mapping = PageMapping(sources: [F.primary, F.copySource], destination: F.destination,
            orderedDestinationPageIDs: rows.map(\.destinationPageID), rows: rows)
        try mapping.validate()
        #expect(mapping.rows[0].destinationPageID == F.a1)
        #expect(mapping.orderedDestinationPageIDs.contains(F.a2) == (kind == .inserted))
        #expect(throws: OperationError.self) {
            try PageMapping.freshCopyRows(from: F.copySource, kind: .retained, excluding: [])
        }
    }

    @Test func mappingChecksTrustedSourceCatalogAndBothDestinationRevisions() throws {
        let mapping = F.mapping()
        try mapping.validate(sources: [F.primary, F.copySource])
        let changed = PageMappingSource(binding: F.b, identity: F.ai, pageIDs: [F.b1, F.b2],
                                        selectedPageIDs: [F.b2, F.b1, F.b2])
        #expect(throws: OperationError.self) { try mapping.validate(sources: [F.primary, changed]) }
        #expect(throws: OperationError.self) { try mapping.validate(sources: [F.copySource, F.primary]) }
        #expect(throws: OperationError.self) {
            try EditingMutationResult(sessionID: F.b.sessionID, delta: F.delta(F.a, F.an, [F.n1, F.n2, F.n3]),
                                       pageMapping: mapping).validate()
        }
        let rows = [F.retained(F.a1, 0), F.retained(F.a2, 0)]
        #expect(throws: OperationError.self) {
            try PageMapping(sources: [F.primary], destination: F.destination,
                orderedDestinationPageIDs: [F.a1, F.a2], rows: rows).validate()
        }
    }

    @Test func fullReplacementBindsDestinationBaseWithoutRetainedRows() throws {
        let mapping = F.replacement()
        #expect(mapping.rows.allSatisfy { $0.kind == .replaced })
        try mapping.validate()
        try mapping.validate(sources: [F.primary, F.copySource])
        #expect(try F.roundTrip(mapping) == mapping)
        let affected = [F.a1, F.a2, F.n1, F.n2, F.n3]
        let result = EditingMutationResult(sessionID: F.a.sessionID, delta: F.delta(F.a, F.an, affected),
                                           pageMapping: mapping)
        try result.validate()
        #expect(try F.roundTrip(result) == result)

        // Keep rows, catalog and carrier internally paired except for the
        // destination base's contradiction with its own catalog source.
        let wrongBase = OperationSourceBinding(sessionID: F.a.sessionID, revisionID: RevisionID(rawValue: F.uuid(23)))
        let wrong = PageMapping(sources: mapping.sources, destination: .init(sessionID: F.a.sessionID,
            baseRevisionID: wrongBase.revisionID, newRevisionID: F.an),
            orderedDestinationPageIDs: mapping.orderedDestinationPageIDs, rows: mapping.rows)
        let wrongDelta = F.delta(wrongBase, F.an, affected)
        #expect(throws: OperationError.self) { try wrong.validate() }
        #expect(throws: OperationError.self) { try wrong.validate(sources: [F.primary, F.copySource]) }
        #expect(throws: OperationError.self) { try wrong.validate(sessionID: F.a.sessionID, delta: wrongDelta) }
        #expect(throws: (any Error).self) { try F.roundTrip(wrong) }
        let wrongResult = EditingMutationResult(sessionID: F.a.sessionID, delta: wrongDelta, pageMapping: wrong)
        #expect(throws: OperationError.self) { try wrongResult.validate() }
        let data = try JSONEncoder().encode(wrongResult)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(EditingMutationResult.self, from: data) }
    }

    @Test func fullCopyAllowsDistinctOutputSessionWithoutADeclaredDestinationSource() throws {
        let output = OperationSourceBinding(sessionID: SessionID(rawValue: F.uuid(3)), revisionID: RevisionID(rawValue: F.uuid(24)))
        let rows = F.mapping().rows.filter { $0.kind == .inserted }
        let mapping = PageMapping(sources: [F.primary, F.copySource], destination: .init(sessionID: output.sessionID,
            baseRevisionID: output.revisionID, newRevisionID: F.an), orderedDestinationPageIDs: rows.map(\.destinationPageID), rows: rows)
        try mapping.validate()
        try mapping.validate(sources: [F.primary, F.copySource])
        #expect(try F.roundTrip(mapping) == mapping)
        // Neither input session is the output; their old pages were not removed.
        let result = EditingMutationResult(sessionID: output.sessionID, delta: F.delta(output, F.an, [F.n1, F.n2, F.n3]),
                                           pageMapping: mapping)
        try result.validate()
        #expect(try F.roundTrip(result) == result)
    }

    @Test func deletionRequiresRemovedPagesInAffectedDelta() throws {
        let mapping = PageMapping(sources: [F.primary], destination: F.destination,
            orderedDestinationPageIDs: [F.a1], rows: [F.retained(F.a1, 0)])
        try mapping.validate()
        #expect(try F.roundTrip(mapping) == mapping)
        // Additional affected retained pages are valid, not an exact-set error.
        for affected in [[F.a2], [F.a1, F.a2]] {
            let result = EditingMutationResult(sessionID: F.a.sessionID, delta: F.delta(F.a, F.an, affected), pageMapping: mapping)
            try result.validate()
            #expect(try F.roundTrip(result) == result)
        }
        let missing = F.delta(F.a, F.an, [])
        #expect(throws: OperationError.self) { try mapping.validate(sessionID: F.a.sessionID, delta: missing) }
        let result = EditingMutationResult(sessionID: F.a.sessionID, delta: missing, pageMapping: mapping)
        #expect(throws: OperationError.self) { try result.validate() }
        let data = try JSONEncoder().encode(result)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(EditingMutationResult.self, from: data) }
    }

    @Test func replacementRequiresRemovedAndCopiedPagesInAffectedDelta() throws {
        let mapping = F.replacement(retainingFirstPage: true)
        try mapping.validate()
        #expect(try F.roundTrip(mapping) == mapping)
        for affected in [[F.a2, F.n1, F.n2, F.n3], [F.a1, F.a2, F.n1, F.n2, F.n3]] {
            let result = EditingMutationResult(sessionID: F.a.sessionID, delta: F.delta(F.a, F.an, affected), pageMapping: mapping)
            try result.validate()
            #expect(try F.roundTrip(result) == result)
        }
        // First omits only removed A2; second omits only copied N3.
        for affected in [[F.n1, F.n2, F.n3], [F.a2, F.n1, F.n2]] {
            let missing = F.delta(F.a, F.an, affected)
            #expect(throws: OperationError.self) { try mapping.validate(sessionID: F.a.sessionID, delta: missing) }
            let result = EditingMutationResult(sessionID: F.a.sessionID, delta: missing, pageMapping: mapping)
            #expect(throws: OperationError.self) { try result.validate() }
            let data = try JSONEncoder().encode(result)
            #expect(throws: (any Error).self) { try JSONDecoder().decode(EditingMutationResult.self, from: data) }
        }
    }

    @Test func geometryAndReorderAllowAffectedRetainedPages() throws {
        for rows in [[F.retained(F.a1, 0), F.retained(F.a2, 1)], [F.retained(F.a2, 1), F.retained(F.a1, 0)]] {
            let mapping = PageMapping(sources: [F.primary], destination: F.destination,
                orderedDestinationPageIDs: rows.map(\.destinationPageID), rows: rows)
            let result = EditingMutationResult(sessionID: F.a.sessionID, delta: F.delta(F.a, F.an, [F.a1, F.a2]), pageMapping: mapping)
            try result.validate()
            #expect(try F.roundTrip(result) == result)
        }
    }

    @Test func jointCommittedResultBindsBothDeltasAndExactMovedLineage() throws {
        let transaction = F.joint()
        try transaction.validate()
        #expect(try F.roundTrip(transaction) == transaction)
        let result = EditingMutationResult(sessionID: F.a.sessionID, delta: F.delta(F.a, F.an, [F.a2]),
                                           jointTransaction: transaction)
        try result.validate()
        #expect(try F.roundTrip(result) == result)
    }

    @Test func jointChecksBothTrustedSourceIdentitiesRevisionsAndManifests() throws {
        let transaction = F.joint()
        let second = PageMappingSource(binding: F.b, identity: F.bi, pageIDs: [F.b1, F.b2], selectedPageIDs: nil)
        try transaction.validate(sources: [F.primary, second])
        for source in [PageMappingSource(binding: F.b, identity: F.ai, pageIDs: [F.b1, F.b2], selectedPageIDs: nil),
                       PageMappingSource(binding: .init(sessionID: F.b.sessionID, revisionID: F.an), identity: F.bi,
                                         pageIDs: [F.b1, F.b2], selectedPageIDs: nil),
                       PageMappingSource(binding: F.b, identity: F.bi, pageIDs: [F.b2, F.b1], selectedPageIDs: nil)] {
            #expect(throws: OperationError.self) { try transaction.validate(sources: [F.primary, source]) }
        }
        #expect(throws: OperationError.self) { try transaction.validate(sources: [second, F.primary]) }
    }

    @Test func jointRefusesPartialCommitAndContradictoryLineageOnRawValues() throws {
        let good = F.joint()
        for commits in [[], [F.a.sessionID], [F.b.sessionID, F.a.sessionID]] {
            #expect(throws: OperationError.self) { try F.joint(commits: commits).validate() }
        }
        #expect(throws: OperationError.self) { try F.joint(documents: Array(good.documents.prefix(1))).validate() }
        #expect(throws: OperationError.self) { try F.joint(documents: [good.documents[0], good.documents[0]]).validate() }
        for outcome in [MultiDocumentTransactionOutcome.noChange, .cancelled, .failed] {
            #expect(throws: OperationError.self) { try F.joint(outcome: outcome).validate() }
        }
        let move = good.movedOccurrences[0]
        let reused = MovedPageOccurrence(source: move.source, sourcePageID: move.sourcePageID,
            selectionIndex: 1, destinationSessionID: move.destinationSessionID, destinationPageID: move.destinationPageID)
        #expect(throws: OperationError.self) { try F.joint(moves: [move, reused]).validate() }
        let stale = MovedPageOccurrence(source: F.b, sourcePageID: F.a2, selectionIndex: 0,
            destinationSessionID: F.b.sessionID, destinationPageID: F.n1)
        #expect(throws: OperationError.self) { try F.joint(moves: [stale]).validate() }
    }

    @Test(arguments: [MultiDocumentTransactionOutcome.noChange, .cancelled, .failed])
    func uncommittedOutcomesCarryNoNewRevisionUndoDeltaOrChangedPages(outcome: MultiDocumentTransactionOutcome) throws {
        let docs = [F.unchanged(F.a, F.ai, [F.a1, F.a2]), F.unchanged(F.b, F.bi, [F.b1, F.b2])]
        let transaction = MultiDocumentRevisionTransaction(transactionID: F.uuid(90), outcome: outcome,
            committedSessionIDs: [], movedOccurrences: [], documents: docs,
            failureCode: outcome == .failed ? .workerCrashed : nil)
        try transaction.validate()
        #expect(try F.roundTrip(transaction) == transaction)
        #expect(transaction.documents.allSatisfy { $0.newRevisionID == nil && $0.delta == nil && $0.undoRevisionID == nil })
        #expect(throws: OperationError.self) {
            try EditingMutationResult(sessionID: F.a.sessionID, delta: F.delta(F.a, F.an, [F.a2]),
                                       jointTransaction: transaction).validate()
        }
        let changed = MultiDocumentRevisionChange(sessionID: F.a.sessionID, sourceIdentity: F.ai,
            baseRevisionID: F.a.revisionID, newRevisionID: nil, undoRevisionID: nil, delta: nil,
            beforePageIDs: [F.a1, F.a2], afterPageIDs: [F.a1])
        #expect(throws: OperationError.self) {
            try MultiDocumentRevisionTransaction(transactionID: F.uuid(90), outcome: outcome, committedSessionIDs: [],
                movedOccurrences: [], documents: [changed, docs[1]], failureCode: outcome == .failed ? .workerCrashed : nil).validate()
        }
    }

    @Test func committedDocumentsRefuseMissingDeltaWrongUndoAndReusedRevisionIdentity() throws {
        let good = F.joint(), source = good.documents[0], destination = good.documents[1]
        let variants = [
            MultiDocumentRevisionChange(sessionID: source.sessionID, sourceIdentity: source.sourceIdentity,
                baseRevisionID: source.baseRevisionID, newRevisionID: source.newRevisionID,
                undoRevisionID: F.b.revisionID, delta: source.delta, beforePageIDs: source.beforePageIDs, afterPageIDs: source.afterPageIDs),
            MultiDocumentRevisionChange(sessionID: source.sessionID, sourceIdentity: source.sourceIdentity,
                baseRevisionID: source.baseRevisionID, newRevisionID: source.newRevisionID,
                undoRevisionID: source.undoRevisionID, delta: nil, beforePageIDs: source.beforePageIDs, afterPageIDs: source.afterPageIDs),
            MultiDocumentRevisionChange(sessionID: source.sessionID, sourceIdentity: source.sourceIdentity,
                baseRevisionID: source.baseRevisionID, newRevisionID: F.bn,
                undoRevisionID: source.undoRevisionID, delta: F.delta(F.a, F.bn, [F.a2]),
                beforePageIDs: source.beforePageIDs, afterPageIDs: source.afterPageIDs)
        ]
        for variant in variants {
            #expect(throws: OperationError.self) { try F.joint(documents: [variant, destination]).validate() }
        }
        let changedOrder = MultiDocumentRevisionChange(sessionID: destination.sessionID, sourceIdentity: destination.sourceIdentity,
            baseRevisionID: destination.baseRevisionID, newRevisionID: destination.newRevisionID,
            undoRevisionID: destination.undoRevisionID, delta: destination.delta,
            beforePageIDs: destination.beforePageIDs, afterPageIDs: [F.b2, F.n1, F.b1])
        #expect(throws: OperationError.self) { try F.joint(documents: [source, changedOrder]).validate() }
    }

    @Test func comparisonBindsBothImmutableSourcesAndInsertedDeletedAlignment() throws {
        let result = F.comparison()
        try result.validate()
        try result.validate(for: F.compareRequest)
        #expect(try F.roundTrip(result) == result)
        #expect(result.pages.map(\.kind) == [.unchanged, .inserted, .unchanged, .deleted])
        #expect(result.pages.compactMap(\.leftPageID) == [F.a1, F.a2, F.a3])
        #expect(result.pages.compactMap(\.rightPageID) == [F.b1, F.b2, F.b3])
        #expect(result.left.identity == F.ai && result.right.identity == F.bi)
        #expect(Set(result.limitations) == Set(CompareLimitation.allCases))
        let otherHash = CompareSource(binding: F.b, identity: F.ai, pages: result.right.pages)
        #expect(throws: OperationError.self) { try result.validate(left: result.left, right: otherHash) }
        let stale = CompareSource(binding: .init(sessionID: F.b.sessionID, revisionID: F.an),
                                  identity: F.bi, pages: result.right.pages)
        #expect(throws: OperationError.self) { try result.validate(left: result.left, right: stale) }
    }

    @Test func unchangedComparisonHasNoMutationCarrierAndChecksEachObservedIdentity() throws {
        let source = F.comparison().left
        let value = CompareResult(left: source, right: source, alignment: .pageTextRenderHeuristic,
            limitations: CompareLimitation.allCases, pages: source.pages.map { F.pair(.unchanged, $0.pageID, $0.pageID) })
        try value.validate()
        try value.validate(for: F.request(.compare(left: F.a, right: F.a, alignment: .pageTextRenderHeuristic)))
        #expect(try F.roundTrip(value) == value)
        #expect(Set(try F.object(value).keys) == ["left", "right", "alignment", "limitations", "pages"])
        let alteredIdentity = SourceIdentity(resourceIdentifier: Data(repeating: 9, count: 16), contentHash: F.ai.contentHash)
        let alteredHash = SourceIdentity(resourceIdentifier: F.ai.resourceIdentifier, contentHash: F.bi.contentHash)
        for identity in [alteredIdentity, alteredHash] {
            let other = CompareSource(binding: F.a, identity: identity, pages: source.pages)
            #expect(throws: OperationError.self) { try value.validate(left: other, right: source) }
            #expect(throws: OperationError.self) { try value.validate(left: source, right: other) }
        }
    }

    @Test func comparisonRefusesPositionalZipMissingDuplicateOrReorderedPagesAndUnlabeledHeuristics() throws {
        let good = F.comparison()
        let invalid: [[ComparePageAlignment]] = [Array(good.pages.dropLast()),
            [good.pages[0], good.pages[0]] + Array(good.pages.dropFirst()),
            [good.pages[2], good.pages[1], good.pages[0], good.pages[3]],
            [F.pair(.unchanged, F.a1, F.b1), F.pair(.unchanged, F.a2, F.b2), F.pair(.unchanged, F.a3, F.b3),
             F.pair(.deleted, F.a3, nil)]]
        for pages in invalid {
            #expect(throws: OperationError.self) { try F.comparison(pages: pages).validate() }
            #expect(throws: (any Error).self) { try F.roundTrip(F.comparison(pages: pages)) }
        }
        #expect(throws: OperationError.self) { try F.comparison(limitations: []).validate() }
        #expect(throws: OperationError.self) { try F.comparison(limitations: good.limitations + [.appearanceSampling]).validate() }
        let wrongSides = [F.pair(.inserted, F.a1, F.b1)] + Array(good.pages.dropFirst())
        #expect(throws: OperationError.self) { try F.comparison(pages: wrongSides).validate() }
    }

    @Test func comparisonBoundsAndGeometryAreFinitePositiveAndPageLocal() throws {
        let good = F.comparison()
        for rect in [PDFRect(x: .nan, y: 0, width: 1, height: 1),
                     PDFRect(x: 0, y: 0, width: .infinity, height: 1),
                     PDFRect(x: 0, y: 0, width: 0, height: 1),
                     PDFRect(x: -1, y: 0, width: 10, height: 10),
                     PDFRect(x: 99, y: 0, width: 2, height: 1)] {
            let changed = ComparePageAlignment(kind: .changed, leftPageID: F.a1, rightPageID: F.b1,
                                               leftBounds: [rect], rightBounds: [])
            #expect(throws: OperationError.self) { try F.comparison(pages: [changed] + Array(good.pages.dropFirst())).validate() }
        }
        let changed = ComparePageAlignment(kind: .changed, leftPageID: F.a1, rightPageID: F.b1,
                                           leftBounds: [.init(x: 1, y: 2, width: 3, height: 4)], rightBounds: [])
        try F.comparison(pages: [changed] + Array(good.pages.dropFirst())).validate()
        let geometry = PageGeometry(mediaBox: F.box, cropBox: F.box, rotationDegrees: 45)
        let badSource = CompareSource(binding: F.a, identity: F.ai, pages: [.init(pageID: F.a1, geometry: geometry)])
        #expect(throws: OperationError.self) { try badSource.validate() }
    }

    @Test func allNewWireObjectsRefuseUnknownAndNullFieldsRecursively() throws {
        try F.closed(F.mapping())
        try F.closed(F.joint())
        try F.closed(F.comparison())
        try F.closed(F.request(.pages(command: .replace(selection: .init(source: F.a, range: .init(pageIDs: [F.a2])),
                                                      sources: [F.selection])), additional: [F.b]))
        try F.closed(F.compareRequest)
    }

    @Test func everyPageCommandKeepsClosedArmFieldsAndLiteralSourceOrder() throws {
        let selected = PageSelection(source: F.a, range: .init(pageIDs: [F.a2, F.a1, F.a2]))
        let targets = PageSelection(source: F.a, range: .init(pageIDs: [F.a2, F.a1]))
        let commands: [PageCommand] = [.reorder(selection: targets), .insert(sources: [F.selection], at: 1),
            .replace(selection: targets, sources: [F.selection]), .extract(selection: selected), .split(groups: [selected]),
            .rotate(selection: selected, degrees: 90), .crop(selection: selected, cropBox: F.box),
            .delete(selection: selected), .resize(selection: selected, mediaBox: F.box),
            .merge(sources: [F.selection, selected, F.selection]), .move(source: selected, destination: F.b, at: 1)]
        for command in commands {
            let request = F.request(.pages(command: command), additional: [F.b])
            try request.validate()
            #expect(try F.roundTrip(request) == request)
            try F.closed(request)
        }
        #expect(commands[9].selections.map(\.source) == [F.b, F.a, F.b])
        #expect(commands[9].selections.map { $0.range.pageIDs } == [[F.b2, F.b1, F.b2], [F.a2, F.a1, F.a2], [F.b2, F.b1, F.b2]])
    }

    @Test func absentOptionalFieldsRefuseExplicitNullAndUnrelatedResultFields() throws {
        func refused<T: Codable>(_ value: T, field: String, inserted: Any = NSNull()) throws {
            _ = try F.roundTrip(value)
            var object = try F.object(value); object[field] = inserted
            let data = try JSONSerialization.data(withJSONObject: object)
            #expect(throws: (any Error).self) { try JSONDecoder().decode(T.self, from: data) }
        }
        try refused(F.primary, field: "selectedPageIDs")
        try refused(F.retained(F.a1, 0), field: "selectionIndex")
        try refused(F.mapping().rows[1], field: "sourceOrdinal")
        try refused(F.joint(), field: "failureCode")
        try refused(F.pair(.inserted, nil, F.b2), field: "leftPageID")
        let request = F.request(.pages(command: .extract(selection: .init(source: F.a, range: .init(pageIDs: [F.a1])))))
        for field in ["additionalSources", "outputIntent", "consentReceipt"] { try refused(request, field: field) }
        let unchanged = F.unchanged(F.a, F.ai, [F.a1, F.a2])
        for field in ["newRevisionID", "undoRevisionID", "delta"] { try refused(unchanged, field: field) }
        let legacy = EditingMutationResult(sessionID: F.a.sessionID, delta: F.delta(F.a, F.an, [F.a2]))
        try refused(legacy, field: "pageMapping")
        try refused(legacy, field: "jointTransaction")
        try refused(F.comparison(), field: "delta", inserted: F.object(F.delta(F.a, F.an, [F.a2])))
    }

    @Test func boundedCollectionsAndWireBytesRefuseOversizeRawAndDecodedValues() throws {
        let many = Array(repeating: F.a1, count: PageOperationLimits.maximumPages + 1)
        #expect(throws: OperationError.self) { try PageSelection(source: F.a, range: .init(pageIDs: many)).validate() }
        #expect(throws: OperationError.self) {
            try PageMappingSource(binding: F.a, identity: F.ai, pageIDs: many, selectedPageIDs: nil).validate()
        }
        #expect(throws: OperationError.self) {
            try PageCommand.merge(sources: Array(repeating: F.selection, count: PageOperationLimits.maximumSources + 1)).validate()
        }
        let tooLarge = Data(repeating: 32, count: WorkerTransportCodec.maximumWireBytes + 1)
        #expect(throws: OperationError.self) { try PageOperationCodec.decode(CompareResult.self, from: tooLarge) }
        let data = try JSONEncoder().encode(PageSelection(source: F.a, range: .init(pageIDs: many)))
        #expect(throws: OperationError.self) { try JSONDecoder().decode(PageSelection.self, from: data) }
    }

    @Test func oldEditingCarrierKeepsExactWireAndRefusesMixedPageResults() throws {
        let legacy = EditingMutationResult(sessionID: F.a.sessionID, delta: F.delta(F.a, F.an, [F.a2]))
        #expect(try F.roundTrip(legacy) == legacy)
        let object = try F.object(legacy)
        #expect(Set(object.keys) == ["sessionID", "delta"])
        #expect(throws: OperationError.self) {
            try EditingMutationResult(sessionID: F.a.sessionID, delta: F.delta(F.a, F.an, [F.a2]),
                pageMapping: F.mapping(), jointTransaction: F.joint()).validate()
        }
    }
}

private nonisolated enum F {
    static func uuid(_ n: UInt8) -> UUID { UUID(uuid: (0x47, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, n)) }
    static let a = OperationSourceBinding(sessionID: SessionID(rawValue: uuid(1)), revisionID: RevisionID(rawValue: uuid(11)))
    static let b = OperationSourceBinding(sessionID: SessionID(rawValue: uuid(2)), revisionID: RevisionID(rawValue: uuid(12)))
    static let an = RevisionID(rawValue: uuid(21)), bn = RevisionID(rawValue: uuid(22))
    static let a1 = PageID(rawValue: uuid(31)), a2 = PageID(rawValue: uuid(32)), a3 = PageID(rawValue: uuid(33))
    static let b1 = PageID(rawValue: uuid(41)), b2 = PageID(rawValue: uuid(42)), b3 = PageID(rawValue: uuid(43))
    static let n1 = PageID(rawValue: uuid(51)), n2 = PageID(rawValue: uuid(52)), n3 = PageID(rawValue: uuid(53))
    static let ai = SourceIdentity(resourceIdentifier: Data(repeating: 1, count: 16), contentHash: String(repeating: "a", count: 64))
    static let bi = SourceIdentity(resourceIdentifier: Data(repeating: 2, count: 16), contentHash: String(repeating: "b", count: 64))
    static let primary = PageMappingSource(binding: a, identity: ai, pageIDs: [a1, a2], selectedPageIDs: nil)
    static let copySource = PageMappingSource(binding: b, identity: bi, pageIDs: [b1, b2], selectedPageIDs: [b2, b1, b2])
    static let selection = PageSelection(source: b, range: .init(pageIDs: [b2, b1, b2]))
    static let destination = PageMappingDestination(sessionID: a.sessionID, baseRevisionID: a.revisionID, newRevisionID: an)
    static let box = PDFRect(x: 0, y: 0, width: 100, height: 200)
    static let geometry = PageGeometry(mediaBox: box, cropBox: box, rotationDegrees: 0)
    static func request(_ command: DocumentCommand, additional: [OperationSourceBinding] = []) -> OperationRequest {
        .init(operationID: uuid(80), sessionID: a.sessionID, expectedRevisionID: a.revisionID,
              command: command, idempotencyKey: uuid(81), additionalSources: additional)
    }
    static var compareRequest: OperationRequest {
        request(.compare(left: a, right: b, alignment: .pageTextRenderHeuristic), additional: [b])
    }
    static func retained(_ page: PageID, _ ordinal: Int) -> PageMappingRow {
        .init(kind: .retained, source: a, sourceHash: ai.contentHash, sourcePageID: page,
              sourceOrdinal: ordinal, selectionIndex: nil, destinationPageID: page)
    }
    static func row(_ value: PageMappingRow, source: OperationSourceBinding? = nil, hash: String? = nil,
                    page: PageID? = nil, index: Int? = nil, destination: PageID? = nil) -> PageMappingRow {
        .init(kind: value.kind, source: source ?? value.source, sourceHash: hash ?? value.sourceHash,
              sourcePageID: page ?? value.sourcePageID, sourceOrdinal: value.sourceOrdinal,
              selectionIndex: index ?? value.selectionIndex, destinationPageID: destination ?? value.destinationPageID)
    }
    static func mapping(rows: [PageMappingRow]? = nil) -> PageMapping {
        let copies = zip([b2, b1, b2], [n1, n2, n3]).enumerated().map { index, pair in
            PageMappingRow(kind: .inserted, source: b, sourceHash: bi.contentHash, sourcePageID: pair.0,
                           sourceOrdinal: nil, selectionIndex: index, destinationPageID: pair.1)
        }
        return .init(sources: [primary, copySource], destination: destination,
                     orderedDestinationPageIDs: [a1, n1, n2, n3, a2], rows: rows ?? ([retained(a1, 0)] + copies + [retained(a2, 1)]))
    }
    static func replacement(retainingFirstPage: Bool = false) -> PageMapping {
        let copies = mapping().rows.filter { $0.kind == .inserted }.map {
            PageMappingRow(kind: .replaced, source: $0.source, sourceHash: $0.sourceHash, sourcePageID: $0.sourcePageID,
                           sourceOrdinal: nil, selectionIndex: $0.selectionIndex, destinationPageID: $0.destinationPageID)
        }
        let rows = (retainingFirstPage ? [retained(a1, 0)] : []) + copies
        return .init(sources: [primary, copySource], destination: destination,
                     orderedDestinationPageIDs: rows.map(\.destinationPageID), rows: rows)
    }
    static func delta(_ binding: OperationSourceBinding, _ next: RevisionID, _ affected: [PageID]) -> EditDelta {
        .init(schemaVersion: 1, baseRevisionID: binding.revisionID, newRevisionID: next, affectedPageIDs: affected,
              affectedResourceIDs: [], undoRevisionID: binding.revisionID,
              preservationReport: .init(preserved: [.text, .images, .annotations, .forms, .links, .metadata, .permissions], lost: []), warnings: [])
    }
    static func unchanged(_ binding: OperationSourceBinding, _ identity: SourceIdentity, _ pages: [PageID]) -> MultiDocumentRevisionChange {
        .init(sessionID: binding.sessionID, sourceIdentity: identity, baseRevisionID: binding.revisionID,
              newRevisionID: nil, undoRevisionID: nil, delta: nil, beforePageIDs: pages, afterPageIDs: pages)
    }
    static func joint(outcome: MultiDocumentTransactionOutcome = .committed, commits: [SessionID]? = nil,
                      documents: [MultiDocumentRevisionChange]? = nil, moves: [MovedPageOccurrence]? = nil) -> MultiDocumentRevisionTransaction {
        .init(transactionID: uuid(90), outcome: outcome, committedSessionIDs: commits ?? [a.sessionID, b.sessionID],
              movedOccurrences: moves ?? [.init(source: a, sourcePageID: a2, selectionIndex: 0,
                                               destinationSessionID: b.sessionID, destinationPageID: n1)],
              documents: documents ?? [
                .init(sessionID: a.sessionID, sourceIdentity: ai, baseRevisionID: a.revisionID,
                      newRevisionID: an, undoRevisionID: a.revisionID, delta: delta(a, an, [a2]),
                      beforePageIDs: [a1, a2], afterPageIDs: [a1]),
                .init(sessionID: b.sessionID, sourceIdentity: bi, baseRevisionID: b.revisionID,
                      newRevisionID: bn, undoRevisionID: b.revisionID, delta: delta(b, bn, [n1]),
                      beforePageIDs: [b1, b2], afterPageIDs: [b1, n1, b2])], failureCode: nil)
    }
    static func pair(_ kind: CompareDifferenceKind, _ left: PageID?, _ right: PageID?) -> ComparePageAlignment {
        .init(kind: kind, leftPageID: left, rightPageID: right, leftBounds: [], rightBounds: [])
    }
    static func comparison(pages: [ComparePageAlignment]? = nil, limitations: [CompareLimitation]? = nil) -> CompareResult {
        .init(left: .init(binding: a, identity: ai, pages: [a1, a2, a3].map { .init(pageID: $0, geometry: geometry) }),
              right: .init(binding: b, identity: bi, pages: [b1, b2, b3].map { .init(pageID: $0, geometry: geometry) }),
              alignment: .pageTextRenderHeuristic, limitations: limitations ?? CompareLimitation.allCases,
              pages: pages ?? [pair(.unchanged, a1, b1), pair(.inserted, nil, b2), pair(.unchanged, a2, b3), pair(.deleted, a3, nil)])
    }
    static func roundTrip<T: Codable>(_ value: T) throws -> T { try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value)) }
    static func object<T: Encodable>(_ value: T) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
    }
    /// Attack every object depth, including nested source identities/UUID wrappers,
    /// geometry/rectangles, deltas and command arms. No alternate production codec.
    static func closed<T: Codable>(_ value: T) throws {
        _ = try roundTrip(value) // positive must admit before negative mutations
        let root = try object(value)
        func variants(_ node: Any) -> [Any] {
            if let object = node as? [String: Any] {
                var unknown = object; unknown["T047Unknown"] = 1
                var result: [Any] = [unknown]
                for (key, child) in object {
                    var null = object; null[key] = NSNull(); result.append(null)
                    for changed in variants(child) { var copy = object; copy[key] = changed; result.append(copy) }
                }
                return result
            }
            if let array = node as? [Any] {
                return array.indices.flatMap { index -> [Any] in
                    variants(array[index]).map { changed in var copy = array; copy[index] = changed; return copy }
                }
            }
            return []
        }
        for variant in variants(root) {
            let data = try JSONSerialization.data(withJSONObject: variant)
            #expect(throws: (any Error).self) { try JSONDecoder().decode(T.self, from: data) }
        }
    }
}
