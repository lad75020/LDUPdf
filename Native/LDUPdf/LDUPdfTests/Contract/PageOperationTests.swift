import Foundation
import Testing
@testable import LDUPdf

/// T046 tests-first source. Current values are tested directly. Proposed wire
/// cases use the REAL closed OperationRequest decoder, not future Swift names.
/// The admission tests are RED candidates, NOT executed RED receipts. They do
/// not certify mapping, a joint commit, cancellation, source safety or compare.
@Suite("T046 page operation contracts")
nonisolated struct PageOperationTests {
    @Test func explicitOrderAndRepeatedOccurrencesSurviveCurrentRangeWire() throws {
        let request = T046Wire.envelope(.extractPages(range: .init(pageIDs: [T046Wire.a4, T046Wire.a2, T046Wire.a4])))
        let decoded = try JSONDecoder().decode(OperationRequest.self, from: JSONEncoder().encode(request))
        try decoded.validate()
        guard case .extractPages(let range) = decoded.command else { throw T046Wire.Failure.wrongCommand }
        #expect(try range.validated(in: T046Wire.manifest).pageIDs == [T046Wire.a4, T046Wire.a2, T046Wire.a4])
        #expect(decoded.sessionID == T046Wire.aSession)
        #expect(decoded.expectedRevisionID == T046Wire.aRevision)
    }

    @Test func retainedPageIDsKeepLiteralReorderAndRejectMissingOrAmbiguousMembership() throws {
        let result = try T046Wire.manifest.reordered(to: [T046Wire.a3, T046Wire.a1, T046Wire.a4, T046Wire.a2])
        #expect(result.pageIDs == [T046Wire.a3, T046Wire.a1, T046Wire.a4, T046Wire.a2])
        #expect(T046Wire.manifest.pageIDs == [T046Wire.a1, T046Wire.a2, T046Wire.a3, T046Wire.a4])
        for order in [[T046Wire.a1, T046Wire.a2, T046Wire.a3],
                      [T046Wire.a1, T046Wire.a2, T046Wire.a2, T046Wire.a4],
                      [T046Wire.a1, T046Wire.a2, T046Wire.a3, T046Wire.b1]] {
            #expect(throws: OperationError(code: .revisionConflict)) { try T046Wire.manifest.reordered(to: order) }
        }
        #expect(throws: OperationError(code: .unsupportedContent)) {
            try OrderedPageRange(pageIDs: [T046Wire.a2]).validated(in: PageManifest(pageIDs: [T046Wire.a2, T046Wire.a2]))
        }
    }

    @Test func duplicateInsertionUsesFreshIDsForEachOccurrenceAndRetainsEveryExistingID() throws {
        let before = T046Wire.manifest
        let insertion = try before.insertingCopies(of: .init(pageIDs: [T046Wire.a4, T046Wire.a2, T046Wire.a4]), at: 1)
        let ids = insertion.copies.map(\.insertedPageID)
        #expect(insertion.copies.map(\.sourcePageID) == [T046Wire.a4, T046Wire.a2, T046Wire.a4])
        #expect(ids.count == 3)
        #expect(Set(ids).count == 3)
        #expect(Set(ids).isDisjoint(with: Set(before.pageIDs)))
        #expect(insertion.manifest.pageIDs == [T046Wire.a1] + ids + [T046Wire.a2, T046Wire.a3, T046Wire.a4])
        #expect(try insertion.manifest.validated() == insertion.manifest)
        #expect(before == T046Wire.manifest)
        let again = try before.insertingCopies(of: .init(pageIDs: [T046Wire.a4, T046Wire.a2, T046Wire.a4]), at: 1)
        #expect(Set(ids).isDisjoint(with: Set(again.copies.map(\.insertedPageID))))
        // This is the existing SAME-manifest copy primitive. Cross-document
        // PageMapping/provenance and inserted PDF content are NOT exercised.
    }

    @Test func currentRangeRejectsEmptyForeignAndMalformedPageIDs() throws {
        #expect(throws: OperationError(code: .unsupportedContent)) {
            try OrderedPageRange(pageIDs: []).validated(in: T046Wire.manifest)
        }
        #expect(throws: OperationError(code: .revisionConflict)) {
            try OrderedPageRange(pageIDs: [T046Wire.a2, T046Wire.b1]).validated(in: T046Wire.manifest)
        }
        // Current domain ranges contain UUID PageIDs, not numeric ordinals or
        // strings. These prove structural refusal, not a future UI range parser.
        let malformedPayloads: [Any] = [[0], [-1], [5], ["3-2"], ["1,,2"], ["2-"], ["all"]]
        for invalid in malformedPayloads {
            let command: [String: Any] = ["extractPages": ["range": ["pageIDs": invalid]]]
            let bytes = try T046Wire.replacingCommand(command, in: T046Wire.envelope(.extractPages(range: .init(pageIDs: [T046Wire.a1]))))
            #expect(throws: DecodingError.self) { try JSONDecoder().decode(OperationRequest.self, from: bytes) }
        }
    }

    @Test(arguments: [-1, 5]) func insertionRejectsInvalidZeroBasedDestination(index: Int) {
        #expect(throws: OperationError(code: .unsupportedContent)) {
            try T046Wire.manifest.insertingCopies(of: .init(pageIDs: [T046Wire.a2]), at: index)
        }
    }

    @Test func currentGeometryRetainsNonFirstRotatedCroppedPageAndRejectsEmptyBoxes() throws {
        let value = PageGeometry(mediaBox: .init(x: 0, y: 0, width: 320, height: 420),
                                 cropBox: .init(x: 10, y: 20, width: 290, height: 370), rotationDegrees: 90)
        #expect(try value.validated() == value)
        #expect(try JSONDecoder().decode(PageGeometry.self, from: JSONEncoder().encode(value)) == value)
        for width in [0.0, -1.0] {
            #expect(throws: OperationError(code: .unsupportedContent)) {
                try PageGeometry(mediaBox: value.mediaBox, cropBox: .init(x: 10, y: 20, width: width, height: 370),
                                 rotationDegrees: 90).validated()
            }
        }
        // Geometry VALUES only; no transform service or rendered-page claim.
    }

    @Test func currentEnvelopeRetainsOrderedDocumentRevisionBindingsAndRefusesDuplicateBinding() throws {
        let request = T046Wire.envelope(.extractPages(range: .init(pageIDs: [T046Wire.a2])), additional: [T046Wire.bBinding])
        let decoded = try JSONDecoder().decode(OperationRequest.self, from: JSONEncoder().encode(request))
        #expect(decoded.additionalSources == [T046Wire.bBinding])
        #expect(decoded.sessionID == T046Wire.aSession)
        #expect(decoded.expectedRevisionID == T046Wire.aRevision)
        #expect(decoded.outputIntent == nil)
        #expect(throws: OperationError(code: .revisionConflict)) {
            try T046Wire.envelope(.extractPages(range: .init(pageIDs: [T046Wire.a2])),
                                 additional: [T046Wire.aBinding]).validate()
        }
        // Synthetic value bindings confer no real source authority, current
        // store membership, permissions, stage verification or commit receipt.
    }

    // MARK: Unavailable binding diagnostics — valid proposed intents must admit
    // T047 owns the final closed wire/model choice. These declared test-local
    // shapes are proposals, not assertions that these production names exist.
    // A thrown CURRENT decoder error here is schema-admission RED only.

    @Test(arguments: ["reorder", "insert", "replace", "extract", "split", "rotate", "crop", "delete", "resize", "merge"])
    func schemaAdmissionForValidPageTransform(operation: String) throws {
        try T046Wire.admit(T046Wire.transform(operation), additional: [T046Wire.bBinding])
    }

    @Test func schemaAdmissionForProposedMappingResultThenInconsistentResultRefusals() throws {
        let control = try T046ResultWire.mutation(session: T046Wire.aSession, base: T046Wire.aRevision,
                                                next: T046ResultWire.aNext, affected: T046ResultWire.inserted)
        let expected = try T046ResultWire.mapping()
        // Actual current result decoder, NOT repeated insert-request admission.
        // Current EditingMutationResult rejects the proposed pageMapping key:
        // schema RED only. Every mutant below is UNREACHED until the intended
        // positive admits and re-encodes exactly, without discarding its data.
        try T046ResultWire.admit(control: control, field: "pageMapping", expected: expected)
        var variants: [(String, [String: Any])] = []
        let rows = try #require(expected["rows"] as? [[String: Any]])
        for (name, rowIndex, key, value) in [
            ("wrong document", 1, "source", try T046Wire.object(T046Wire.aBinding)),
            ("stale row revision", 1, "source", try T046Wire.object(OperationSourceBinding(
                sessionID: T046Wire.bSession, revisionID: T046Wire.aRevision))),
            ("row hash differs from bound source", 1, "sourceHash", String(repeating: "c", count: 64)),
            ("foreign source page", 1, "sourcePageID", try T046Wire.object(T046Wire.a1)),
            ("repeated occurrence collapsed", 3, "selectionIndex", 0),
            ("reused inserted identity", 3, "destinationPageID", try T046Wire.object(T046ResultWire.inserted[0])),
            ("retained identity replaced", 0, "destinationPageID", try T046Wire.object(T046ResultWire.inserted[0]))
        ] as [(String, Int, String, Any)] {
            var changed = expected, alteredRows = rows
            alteredRows[rowIndex][key] = value; changed["rows"] = alteredRows
            variants.append((name, changed))
        }
        var reordered = expected, reorderedRows = rows
        reorderedRows.swapAt(1, 2); reordered["rows"] = reorderedRows
        variants.append(("row order contradicts explicit destination order", reordered))
        for key in ["baseRevisionID", "newRevisionID"] {
            var changed = expected
            var destination = try #require(changed["destination"] as? [String: Any])
            destination[key] = try T046Wire.object(T046Wire.bRevision); changed["destination"] = destination
            variants.append(("destination " + key + " contradicts delta", changed))
        }
        for (name, invalid) in variants {
            try T046ResultWire.requireRefusal(control: control, field: "pageMapping", invalid: invalid, name: name)
        }
        // External source/current-store freshness and real generated mapping
        // remain BLOCKED: this codec probe has no source observation/service.
    }

    @Test func schemaAdmissionForProposedJointResultThenPartialOrContradictoryResultRefusals() throws {
        let control = try T046ResultWire.mutation(session: T046Wire.aSession, base: T046Wire.aRevision,
                                                next: T046ResultWire.aNext, affected: [T046Wire.a2, T046Wire.a4])
        let expected = try T046ResultWire.joint()
        try T046ResultWire.admit(control: control, field: "jointTransaction", expected: expected)
        // Current schema refuses the intended positive. These executable
        // negative-result assertions are authored but UNREACHED, not runtime
        // partial-commit/rollback/cancellation/source-safety coverage.
        var partial = expected
        let expectedDocuments = try #require(expected["documents"] as? [[String: Any]])
        partial["documents"] = Array(expectedDocuments.prefix(1))
        try T046ResultWire.requireRefusal(control: control, field: "jointTransaction", invalid: partial, name: "missing destination result")
        partial = expected; partial["committedSessionIDs"] = try T046Wire.object([T046Wire.aSession])
        try T046ResultWire.requireRefusal(control: control, field: "jointTransaction", invalid: partial, name: "only source committed")
        for (name, index, key, value) in [
            ("wrong destination session", 1, "sessionID", try T046Wire.object(T046Wire.aSession)),
            ("stale source base contradicts delta", 0, "baseRevisionID", try T046Wire.object(T046Wire.bRevision)),
            ("wrong destination undo", 1, "undoRevisionID", try T046Wire.object(T046Wire.aRevision)),
            ("destination new equals base", 1, "newRevisionID", try T046Wire.object(T046Wire.bRevision))
        ] {
            var changed = expected
            var documents = try #require(expected["documents"] as? [[String: Any]])
            documents[index][key] = value; changed["documents"] = documents
            try T046ResultWire.requireRefusal(control: control, field: "jointTransaction", invalid: changed, name: name)
        }
        var cancelled = expected; cancelled["outcome"] = "cancelled"
        try T046ResultWire.requireRefusal(control: control, field: "jointTransaction", invalid: cancelled,
                                          name: "cancelled result still asserts two committed deltas")
        var badLineage = expected
        var occurrences = try #require(expected["movedOccurrences"] as? [[String: Any]])
        occurrences[1]["destinationPageID"] = try T046Wire.object(T046ResultWire.moved[0])
        badLineage["movedOccurrences"] = occurrences
        try T046ResultWire.requireRefusal(control: control, field: "jointTransaction", invalid: badLineage,
                                          name: "two moved occurrences reuse one destination identity")
        // A VALID cancellation/no-change result cannot use this required-delta
        // editing carrier. Its model admission and real joint commit stay
        // BLOCKED pending the actual T047/T050 interface; no fake result type.
    }

    @Test func schemaAdmissionForJointPrivateMoveIntent() throws {
        // A:[A1,A2,A3,A4] -> [A1,A3]; B:[B1,B2] -> [B1,NEW(A2),NEW(A4),B2].
        // Required downstream: exactly two per-document deltas with actual
        // base/new/undo IDs and locality; both commits become visible together
        // or neither does. Stale either base/source, cancel before joint commit
        // or second-stage failure: neither current revision/history advances.
        // Originals remain at their selected paths with exact bytes. No user
        // file deletion, external publication or T050 ledger is implemented.
        let payload: [String: Any] = ["source": try T046Wire.selection(T046Wire.aBinding, [T046Wire.a2, T046Wire.a4]),
                                      "destination": try T046Wire.object(T046Wire.bBinding), "at": 1]
        try T046Wire.admit(["pages": ["command": ["move": payload]]], additional: [T046Wire.bBinding])
    }

    @Test func schemaAdmissionForReadOnlyInsertedDeletedComparison() throws {
        // Independent literal alignment, one-based (left,right,kind):
        // (1,1,unchanged),(nil,2,inserted),(2,3,unchanged),
        // (3,nil,deleted),(4,4,unchanged). Never positional zip after X.
        // T047/T049 must supply an ACTUAL immutable result bound to both
        // source identities/hashes and exact current revisions, label finite
        // text/render heuristic limits, and leave bytes/history/dirty unchanged.
        try T046Wire.admit(T046Wire.compare(), additional: [T046Wire.bBinding])
    }

    @Test func currentClosedDecoderRefusesUndeclaredCommandWithoutTreatingItAsCancelledOrStale() throws {
        let command: [String: Any] = ["T046UndeclaredCommand": [:]]
        let bytes = try T046Wire.replacingCommand(command, in: T046Wire.envelope(.extractPages(range: .init(pageIDs: [T046Wire.a1]))))
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(OperationRequest.self, from: bytes) }
        // This protected refusal is not a stale-source, cancellation, joint
        // transaction rollback, comparison or filesystem-safety test.
    }
}

private nonisolated enum T046Wire {
    enum Failure: Error { case object, wrongCommand, envelopeChanged, unknownRecipe }
    static func uuid(_ suffix: String) -> UUID { UUID(uuidString: "46000000-0000-0000-0000-" + suffix)! }
    static let aSession = SessionID(rawValue: uuid("000000000001"))
    static let bSession = SessionID(rawValue: uuid("000000000002"))
    static let aRevision = RevisionID(rawValue: uuid("000000000011"))
    static let bRevision = RevisionID(rawValue: uuid("000000000012"))
    static let aBinding = OperationSourceBinding(sessionID: aSession, revisionID: aRevision)
    static let bBinding = OperationSourceBinding(sessionID: bSession, revisionID: bRevision)
    static let a1 = PageID(rawValue: uuid("000000000101"))
    static let a2 = PageID(rawValue: uuid("000000000102"))
    static let a3 = PageID(rawValue: uuid("000000000103"))
    static let a4 = PageID(rawValue: uuid("000000000104"))
    static let b1 = PageID(rawValue: uuid("000000000201"))
    static let b2 = PageID(rawValue: uuid("000000000202"))
    static let manifest = PageManifest(pageIDs: [a1, a2, a3, a4])

    static func envelope(_ command: DocumentCommand, additional: [OperationSourceBinding] = []) -> OperationRequest {
        OperationRequest(operationID: uuid("000000000301"), sessionID: aSession, expectedRevisionID: aRevision,
                         command: command, idempotencyKey: uuid("000000000401"), additionalSources: additional)
    }
    static func object<T: Encodable>(_ value: T) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
    }
    static func selection(_ binding: OperationSourceBinding, _ pages: [PageID]) throws -> [String: Any] {
        ["source": try object(binding), "range": try object(OrderedPageRange(pageIDs: pages))]
    }
    static func replacingCommand(_ command: [String: Any], in request: OperationRequest) throws -> Data {
        guard var root = try object(request) as? [String: Any] else { throw Failure.object }
        root["command"] = command // The ONLY replaced production subtree.
        let bytes = try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
        guard var replaced = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              var original = try object(request) as? [String: Any] else { throw Failure.object }
        replaced.removeValue(forKey: "command"); original.removeValue(forKey: "command")
        guard try JSONSerialization.data(withJSONObject: replaced, options: [.sortedKeys]) ==
                  JSONSerialization.data(withJSONObject: original, options: [.sortedKeys]) else { throw Failure.envelopeChanged }
        return bytes
    }
    static func admit(_ command: [String: Any], additional: [OperationSourceBinding]) throws {
        let request = envelope(.extractPages(range: .init(pageIDs: [a2])), additional: additional)
        try request.validate()
        // Establish a valid real encoded envelope first; proposed payloads do
        // not create an alternate decoder, port, domain model or success path.
        let control = try JSONDecoder().decode(OperationRequest.self, from: JSONEncoder().encode(request))
        #expect(control == request)
        let decoded = try JSONDecoder().decode(OperationRequest.self, from: replacingCommand(command, in: request))
        try decoded.validate() // Current schema refusal propagates as real RED.
        #expect(decoded.operationID == request.operationID)
        #expect(decoded.sessionID == request.sessionID)
        #expect(decoded.expectedRevisionID == request.expectedRevisionID)
        #expect(decoded.additionalSources == request.additionalSources)
        #expect(decoded.outputIntent == nil)
        #expect(decoded.consentReceipt == nil)
        #expect(try JSONSerialization.data(withJSONObject: object(decoded.command), options: [.sortedKeys]) ==
                    JSONSerialization.data(withJSONObject: command, options: [.sortedKeys]))
        // Admission alone cannot inspect absent production mapping/result/
        // joint-commit bindings. See the handoff's downstream assertion matrix.
    }
    static func transform(_ operation: String) throws -> [String: Any] {
        let selected = try selection(aBinding, [a2, a4])
        let payload: [String: Any]
        switch operation {
        case "reorder": payload = ["selection": try selection(aBinding, [a3, a1, a4, a2])]
        case "insert": payload = ["sources": [try selection(bBinding, [b2, b1, b2])], "at": 1]
        case "replace": payload = ["selection": selected, "sources": [try selection(bBinding, [b2, b2])]]
        case "extract", "delete": payload = ["selection": selected]
        case "split": payload = ["groups": [try selection(aBinding, [a3, a1]), try selection(aBinding, [a4, a2])]]
        case "rotate": payload = ["selection": selected, "degrees": 90]
        case "crop": payload = ["selection": selected, "cropBox": try object(PDFRect(x: 20, y: 30, width: 260, height: 330))]
        case "resize": payload = ["selection": selected, "mediaBox": try object(PDFRect(x: 0, y: 0, width: 600, height: 780))]
        case "merge": payload = ["sources": [try selection(bBinding, [b2, b1]), try selection(aBinding, [a4, a2, a4])]]
        default: throw Failure.unknownRecipe
        }
        return ["pages": ["command": [operation: payload]]]
    }
    static func compare() throws -> [String: Any] {
        ["compare": ["left": try object(aBinding), "right": try object(bBinding), "alignment": "pageTextRenderHeuristic"]]
    }
}

/// Literal expected-result JSON proposals, never a production model, service,
/// mapper or success receipt. ONLY the actual EditingMutationResult decoder
/// produces decoded values. These synthetic value fixtures confer no authority.
private nonisolated enum T046ResultWire {
    static let aNext = RevisionID(rawValue: T046Wire.uuid("000000000021"))
    static let bNext = RevisionID(rawValue: T046Wire.uuid("000000000022"))
    static let inserted = ["000000000501", "000000000502", "000000000503"].map { PageID(rawValue: T046Wire.uuid($0)) }
    static let moved = ["000000000504", "000000000505"].map { PageID(rawValue: T046Wire.uuid($0)) }
    static let aHash = String(repeating: "a", count: 64), bHash = String(repeating: "b", count: 64)

    static func mutation(session: SessionID, base: RevisionID, next: RevisionID, affected: [PageID]) throws -> [String: Any] {
        let value = EditingMutationResult(sessionID: session, delta: EditDelta(schemaVersion: 1,
            baseRevisionID: base, newRevisionID: next, affectedPageIDs: affected, affectedResourceIDs: [],
            undoRevisionID: base, preservationReport: PreservationReport(
                preserved: [.text, .images, .annotations, .forms, .links, .metadata, .permissions], lost: []), warnings: []))
        let object = try T046Wire.object(value)
        return try #require(object as? [String: Any])
    }
    static func bytes(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
    static func decode(_ object: [String: Any]) throws -> EditingMutationResult {
        let value = try JSONDecoder().decode(EditingMutationResult.self, from: bytes(object))
        try value.delta.validate()
        return value
    }
    static func admit(control: [String: Any], field: String, expected: [String: Any]) throws {
        let baseline = try decode(control)
        let baselineObject = try T046Wire.object(baseline)
        let baselineRoot = try #require(baselineObject as? [String: Any])
        let baselineBytes = try bytes(baselineRoot), controlBytes = try bytes(control)
        try #require(baselineBytes == controlBytes)
        var proposal = control; proposal[field] = expected
        let actual = try decode(proposal) // Frozen decoder refuses unknown result key here.
        // Future admission may not ignore/drop fields: compare the production
        // value's full encoded tree to independent literal expected-result JSON.
        let actualObject = try T046Wire.object(actual)
        let actualRoot = try #require(actualObject as? [String: Any])
        let actualBytes = try bytes(actualRoot), expectedBytes = try bytes(proposal)
        try #require(actualBytes == expectedBytes)
    }
    static func requireRefusal(control: [String: Any], field: String, invalid: [String: Any], name: String) throws {
        var proposal = control; proposal[field] = invalid
        var refused = false
        do { _ = try decode(proposal) } catch { refused = true }
        #expect(refused, "Actual result decoder/validator must refuse: \(name)")
    }
    static func mapping() throws -> [String: Any] {
        let a = T046Wire.aBinding, b = T046Wire.bBinding
        func retained(_ page: PageID, _ ordinal: Int) throws -> [String: Any] {
            ["kind": "retained", "source": try T046Wire.object(a), "sourceHash": aHash,
             "sourcePageID": try T046Wire.object(page), "sourceOrdinal": ordinal,
             "destinationPageID": try T046Wire.object(page)]
        }
        func copy(_ page: PageID, _ occurrence: Int, _ destination: PageID) throws -> [String: Any] {
            ["kind": "inserted", "source": try T046Wire.object(b), "sourceHash": bHash,
             "sourcePageID": try T046Wire.object(page), "selectionIndex": occurrence,
             "destinationPageID": try T046Wire.object(destination)]
        }
        return [
            "sources": [
                ["binding": try T046Wire.object(a), "identity": try T046Wire.object(SourceIdentity(
                    resourceIdentifier: Data(repeating: 1, count: 16), contentHash: aHash)),
                 "pageIDs": try T046Wire.object([T046Wire.a1, T046Wire.a2, T046Wire.a3, T046Wire.a4])],
                ["binding": try T046Wire.object(b), "identity": try T046Wire.object(SourceIdentity(
                    resourceIdentifier: Data(repeating: 2, count: 16), contentHash: bHash)),
                 "pageIDs": try T046Wire.object([T046Wire.b1, T046Wire.b2]),
                 "selectedPageIDs": try T046Wire.object([T046Wire.b2, T046Wire.b1, T046Wire.b2])]
            ],
            "destination": ["sessionID": try T046Wire.object(T046Wire.aSession),
                            "baseRevisionID": try T046Wire.object(T046Wire.aRevision), "newRevisionID": try T046Wire.object(aNext)],
            "orderedDestinationPageIDs": try T046Wire.object([T046Wire.a1, inserted[0], inserted[1], inserted[2],
                                                               T046Wire.a2, T046Wire.a3, T046Wire.a4]),
            "rows": [try retained(T046Wire.a1, 0), try copy(T046Wire.b2, 0, inserted[0]),
                     try copy(T046Wire.b1, 1, inserted[1]), try copy(T046Wire.b2, 2, inserted[2]),
                     try retained(T046Wire.a2, 1), try retained(T046Wire.a3, 2), try retained(T046Wire.a4, 3)]
        ]
    }
    static func joint() throws -> [String: Any] {
        let source = try mutation(session: T046Wire.aSession, base: T046Wire.aRevision, next: aNext,
                                  affected: [T046Wire.a2, T046Wire.a4])
        let destination = try mutation(session: T046Wire.bSession, base: T046Wire.bRevision, next: bNext, affected: moved)
        let sourceDelta = try #require(source["delta"]), destinationDelta = try #require(destination["delta"])
        return ["transactionID": T046Wire.uuid("000000000601").uuidString, "outcome": "committed",
                "committedSessionIDs": try T046Wire.object([T046Wire.aSession, T046Wire.bSession]),
                "movedOccurrences": [
                    ["source": try T046Wire.object(T046Wire.aBinding), "sourcePageID": try T046Wire.object(T046Wire.a2),
                     "selectionIndex": 0, "destinationSessionID": try T046Wire.object(T046Wire.bSession),
                     "destinationPageID": try T046Wire.object(moved[0])],
                    ["source": try T046Wire.object(T046Wire.aBinding), "sourcePageID": try T046Wire.object(T046Wire.a4),
                     "selectionIndex": 1, "destinationSessionID": try T046Wire.object(T046Wire.bSession),
                     "destinationPageID": try T046Wire.object(moved[1])]
                ],
                "documents": [
                    ["sessionID": try T046Wire.object(T046Wire.aSession), "sourceIdentity": try T046Wire.object(SourceIdentity(
                        resourceIdentifier: Data(repeating: 1, count: 16), contentHash: aHash)),
                     "baseRevisionID": try T046Wire.object(T046Wire.aRevision), "newRevisionID": try T046Wire.object(aNext),
                     "undoRevisionID": try T046Wire.object(T046Wire.aRevision), "delta": sourceDelta,
                     "beforePageIDs": try T046Wire.object([T046Wire.a1, T046Wire.a2, T046Wire.a3, T046Wire.a4]),
                     "afterPageIDs": try T046Wire.object([T046Wire.a1, T046Wire.a3])],
                    ["sessionID": try T046Wire.object(T046Wire.bSession), "sourceIdentity": try T046Wire.object(SourceIdentity(
                        resourceIdentifier: Data(repeating: 2, count: 16), contentHash: bHash)),
                     "baseRevisionID": try T046Wire.object(T046Wire.bRevision), "newRevisionID": try T046Wire.object(bNext),
                     "undoRevisionID": try T046Wire.object(T046Wire.bRevision), "delta": destinationDelta,
                     "beforePageIDs": try T046Wire.object([T046Wire.b1, T046Wire.b2]),
                     "afterPageIDs": try T046Wire.object([T046Wire.b1, moved[0], moved[1], T046Wire.b2])]
                ]]
    }
}
