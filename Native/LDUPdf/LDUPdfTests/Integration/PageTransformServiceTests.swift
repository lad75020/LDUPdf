import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// T048 TESTS-FIRST, UNRUN. No PageTransformService symbol is invented here.
/// Every downstream scenario first crosses the REAL production stage decoder.
/// Baseline refuses phase/pageTransform: admission RED only, not transform RED.
/// The proposed sidebands are described in test-source-handoff.md.
@MainActor final class PageTransformServiceTests: XCTestCase {
    func testPageTransformStageAdmissionRetainsExactEnvelopeAndSourceCatalog() throws {
        _ = try T048Wire.admit(T048Wire.reorder)
    }

    func testReorderProducesActualPDFAndRetainsPageIDs() async throws {
        try await positive(T048Wire.reorder,
            pages: [[F.a3, F.a1, F.a4, F.a2]], rows: [[.keep(2), .keep(0), .keep(3), .keep(1)]])
    }

    func testInsertRepeatedSourceOccurrencesGetDistinctFreshIDs() async throws {
        try await positive(.insert(sources: [T048Wire.b([1, 0, 1])], at: 1),
            pages: [[F.a1, F.b2, F.b1, F.b2, F.a2, F.a3, F.a4]],
            rows: [[.keep(0), .copyB(1), .copyB(0), .copyB(1), .keep(1), .keep(2), .keep(3)]])
    }

    func testReplaceRemovesSelectedIDsAndPreservesRemainingRelativeOrder() async throws {
        try await positive(.replace(selection: T048Wire.a([1, 2]), sources: [T048Wire.b([1, 1])]),
            pages: [[F.a1, F.b2, F.b2, F.a4]],
            rows: [[.keep(0), .copyB(1, kind: .replaced), .copyB(1, kind: .replaced), .keep(3)]])
    }

    func testExtractKeepsLiteralOrderAndRepeatedOccurrencesAsStagedValues() async throws {
        try await positive(.extract(selection: T048Wire.a([3, 1, 3])),
            pages: [[F.a4, F.a2, F.a4]], rows: [[.copyA(3), .copyA(1), .copyA(3)]])
    }

    func testSplitReturnsOrderedIndependentStagedOutputsWithoutPublication() async throws {
        try await positive(.split(groups: [T048Wire.a([2, 0]), T048Wire.a([3, 1, 3])]),
            pages: [[F.a3, F.a1], [F.a4, F.a2, F.a4]],
            rows: [[.copyA(2), .copyA(0)], [.copyA(3), .copyA(1), .copyA(3)]])
    }

    func testRotateIsRelativeAndKeepsUnselectedGeometry() async throws {
        try await positive(.rotate(selection: T048Wire.a([1, 3]), degrees: 90),
            pages: [[F.a1, F.a2.changed(rotation: 180), F.a3, F.a4.changed(rotation: 0)]], rows: [T048Row.unchanged])
    }

    func testCropUsesUnrotatedPDFSpaceOnNonFirstPage() async throws {
        try await positive(.crop(selection: T048Wire.a([1]), cropBox: .init(x: 20, y: 30, width: 260, height: 330)),
            pages: [[F.a1, F.a2.changed(crop: [20, 30, 280, 360]), F.a3, F.a4]], rows: [T048Row.unchanged])
    }

    func testDeleteKeepsExactRemainingOrderAndIDs() async throws {
        try await positive(.delete(selection: T048Wire.a([1, 3])), pages: [[F.a1, F.a3]], rows: [[.keep(0), .keep(2)]])
    }

    func testResizeChangesOnlyRequestedMediaBox() async throws {
        try await positive(.resize(selection: T048Wire.a([1]), mediaBox: .init(x: 0, y: 0, width: 600, height: 780)),
            pages: [[F.a1, F.a2.changed(media: [0, 0, 600, 780]), F.a3, F.a4]], rows: [T048Row.unchanged])
    }

    func testMergeHonorsFileOrderExplicitRangesAndDuplicates() async throws {
        try await positive(.merge(sources: [T048Wire.b([1, 0]), T048Wire.a([3, 1, 3])]),
            pages: [[F.b2, F.b1, F.a4, F.a2, F.a4]],
            rows: [[.copyB(1), .copyB(0), .copyA(3), .copyA(1), .copyA(3)]])
    }

    func testCurrentMembershipPermutationAndDestinationBoundsRefuseAfterPositiveGate() async throws {
        try await positive(T048Wire.reorder, pages: [[F.a3, F.a1, F.a4, F.a2]], rows: [[.keep(2), .keep(0), .keep(3), .keep(1)]])
        let foreign = PageSelection(source: T048Wire.aBinding, range: .init(pageIDs: [T048Wire.bIDs[0]]))
        try await refusal(.delete(selection: foreign), code: .revisionConflict)
        try await refusal(.reorder(selection: T048Wire.a([0, 1, 2])), code: .revisionConflict)
        try await refusal(.insert(sources: [T048Wire.b([0])], at: 5), code: .unsupportedContent)
        try await refusal(.delete(selection: T048Wire.a([0, 1, 2, 3])), code: .unsupportedContent)
        try await refusal(.crop(selection: T048Wire.a([1]), cropBox: .init(x: 300, y: 400, width: 30, height: 30)), code: .unsupportedContent)
        try await refusal(.resize(selection: T048Wire.a([1]), mediaBox: .init(x: 0, y: 0, width: 40, height: 50)), code: .unsupportedContent)
    }

    func testStaleCatalogAndChangedDescriptorBytesRefuseWithoutStage() async throws {
        _ = try T048Wire.admit(T048Wire.reorder) // Never count blanket legacy refusal as a negative pass.
        var root = try T048Wire.proposal(T048Wire.reorder)
        var payload = try XCTUnwrap(root["pageTransform"] as? [String: Any])
        var catalog = try XCTUnwrap(payload["sources"] as? [[String: Any]])
        var binding = try XCTUnwrap(catalog[0]["binding"] as? [String: Any])
        binding["revisionID"] = try T048Wire.object(RevisionID(rawValue: UUID()))
        catalog[0]["binding"] = binding; payload["sources"] = catalog; root["pageTransform"] = payload
        XCTAssertThrowsError(try T048Wire.decode(root)) { XCTAssertEqual(($0 as? OperationError)?.code, .revisionConflict) }
        try await refusal(T048Wire.reorder, code: .sourceChanged, changedSource: true)
    }

    func testPagePayloadRejectsNullUnknownAndUnrelatedPhaseAfterValidAdmission() throws {
        let valid = try T048Wire.proposal(T048Wire.reorder)
        _ = try T048Wire.decode(valid)
        var null = valid; null["pageTransform"] = NSNull()
        var unknown = valid
        var payload = try XCTUnwrap(unknown["pageTransform"] as? [String: Any]); payload["unexpected"] = true
        unknown["pageTransform"] = payload
        var unrelated = valid; unrelated["phase"] = "roundTrip"
        for invalid in [null, unknown, unrelated] {
            XCTAssertThrowsError(try T048Wire.decode(invalid)) { XCTAssertEqual(($0 as? OperationError)?.code, .unsupportedContent) }
        }
    }

    func testCancellationBeforeDispatchLeavesNoCandidateAndDrains() async throws {
        _ = try T048Wire.admit(T048Wire.reorder)
        try await refusal(T048Wire.reorder, code: .cancelled, cancelled: true)
    }

    func testCopyOnlyProtectionCannotAuthorizePageEditingEvenAsOwner() async throws {
        _ = try T048Wire.admit(T048Wire.reorder)
        let protected = try await Task.detached { try NativeExecutionLane.queue.sync {
            let document = try XCTUnwrap(PDFDocument(data: F.pdf(F.a)))
            return try XCTUnwrap(document.dataRepresentation(options: [
                PDFDocumentWriteOption.ownerPasswordOption.rawValue: "T048-synthetic-owner",
                PDFDocumentWriteOption.userPasswordOption.rawValue: "T048-synthetic-user",
                PDFDocumentWriteOption.accessPermissionsOption.rawValue: NSNumber(value: 16)]))
        }}.value
        try await refusal(T048Wire.reorder, code: .permissionDenied, sourceA: protected,
            credential: EphemeralPDFCredential(password: "T048-synthetic-owner"))
    }

    func testMoveRemainsUnsupportedAtT048Boundary() throws {
        _ = try T048Wire.admit(T048Wire.reorder)
        XCTAssertThrowsError(try T048Wire.admit(.move(source: T048Wire.a([1]), destination: T048Wire.bBinding, at: 1))) {
            XCTAssertEqual(($0 as? OperationError)?.code, .unsupportedContent)
        }
    }

    func testSignaturePresenceWithoutExactConsentBlocksCandidate() async throws {
        _ = try T048Wire.admit(T048Wire.reorder)
        try await refusal(T048Wire.reorder, code: .fidelityRequiresReview, sourceA: F.pdf(F.a, signed: true))
    }

    func testRichReorderRemapsOutlineLinkWidgetAndNoteOrBlocksFidelity() async throws {
        _ = try T048Wire.admit(T048Wire.reorder)
        let (reply, stage, catalog) = try await execute(T048Wire.reorder, sourceA: F.pdf(F.a, rich: true))
        if let error = reply.error {
            XCTAssertEqual(error.code, .fidelityRequiresReview)
            XCTAssertTrue(stage.isEmpty)
            return // Blocking refusal, explicitly not a rich-input positive qualification.
        }
        let products = try T048Wire.outputs(reply)
        XCTAssertEqual(products.count, 1)
        let output = try XCTUnwrap(products.first)
        XCTAssertEqual(stage, output.bytes)
        try T048Wire.assertMapping(output.mapping, expected: [.keep(2), .keep(0), .keep(3), .keep(1)], catalog: catalog)
        try await Task.detached { try NativeExecutionLane.queue.sync {
            try T048NativeAssert.rich(output.bytes)
        }}.value
    }

    // MARK: Real current RPC; downstream helpers are unreachable on baseline.
    private typealias F = T048SyntheticPDF

    private func positive(_ command: PageCommand, pages: [[F.Page]], rows: [[T048Row]]) async throws {
        _ = try T048Wire.admit(command)
        let (reply, stage, catalog) = try await execute(command)
        XCTAssertNil(reply.error, "Plain supported fixtures must produce real outputs; blanket refusal is not delivery")
        if let error = reply.error { throw error }
        let outputs = try T048Wire.outputs(reply)
        XCTAssertEqual(outputs.count, pages.count)
        XCTAssertEqual(outputs.count, rows.count)
        XCTAssertEqual(stage, try XCTUnwrap(outputs.first).bytes)
        var copiedIDs = Set<PageID>(), revisions = Set<RevisionID>()
        for (index, output) in outputs.enumerated() {
            guard index < pages.count, index < rows.count else { throw OperationError(code: .verificationFailed) }
            try T048Wire.assertMapping(output.mapping, expected: rows[index], catalog: catalog)
            XCTAssertTrue(revisions.insert(output.mapping.destination.newRevisionID).inserted)
            for row in output.mapping.rows where row.kind != .retained {
                XCTAssertTrue(copiedIDs.insert(row.destinationPageID).inserted, "Copies must also be fresh across split outputs")
            }
            let expected = pages[index], bytes = output.bytes
            try await Task.detached { try NativeExecutionLane.queue.sync {
                try T048NativeAssert.pdf(bytes, pages: expected)
            }}.value
        }
    }

    private func refusal(_ command: PageCommand, code: OperationErrorCode, sourceA: Data? = nil,
                         credential: EphemeralPDFCredential? = nil, changedSource: Bool = false, cancelled: Bool = false) async throws {
        // This gate is outside the catch. A missing page stage must FAIL the test.
        _ = try T048Wire.admit(T048Wire.reorder)
        do {
            let (reply, stage, _) = try await execute(command, sourceA: sourceA, credential: credential,
                changedSource: changedSource, cancelled: cancelled)
            XCTAssertEqual(reply.error?.code, code)
            XCTAssertNil(reply.stage)
            XCTAssertTrue(stage.isEmpty)
            XCTAssertNil(try T048Wire.dictionary(reply)["pageTransform"])
        } catch {
            XCTAssertEqual((error as? OperationError)?.code, code)
        }
    }

    private func execute(_ command: PageCommand, sourceA: Data? = nil, credential: EphemeralPDFCredential? = nil,
                         changedSource: Bool = false, cancelled: Bool = false)
        async throws -> (FoundationStageReply, Data, [PageMappingSource]) {
        let files = try await Task.detached { try T048Files.make(a: sourceA ?? F.pdf(F.a), usesB: T048Wire.usesB(command)) }.value
        let client = DocumentWorkerClient()
        var didChange = false
        do {
            let proposal = try T048Wire.proposal(command, descriptors: files.descriptors, stage: files.stageDescriptor)
            let request = try T048Wire.decode(proposal)
            if changedSource { try await Task.detached { try files.changeA() }.value; didChange = true }
            let reply: FoundationStageReply
            if cancelled {
                let task = Task { @MainActor in
                    try await client.execute(request, credential: credential, sources: files.sources, stages: [files.stage])
                }
                task.cancel()
                reply = try await task.value
            } else {
                reply = try await client.execute(request, credential: credential, sources: files.sources, stages: [files.stage])
            }
            XCTAssertTrue(client.foundationDrained)
            try reply.validate(for: request)
            let bytes = try await Task.detached { try files.stageBytes() }.value
            let catalog = T048Wire.catalog(files.descriptors)
            client.close()
            let changed = didChange
            try await Task.detached { try files.finish(changed: changed) }.value
            return (reply, bytes, catalog)
        } catch {
            XCTAssertTrue(client.foundationDrained, "A terminal throw must leave the current operation drained")
            client.close()
            // No native success, mapping or clean-drain assertion is inferred from an error.
            let empty = try await Task.detached { try files.stageBytes().isEmpty }.value
            XCTAssertTrue(empty, "Thrown refusal must not leave a candidate")
            let changed = didChange
            try await Task.detached { try files.finish(changed: changed) }.value
            throw error
        }
    }
}

nonisolated struct T048Row: Sendable {
    let kind: PageMappingKind
    let fromB: Bool
    let ordinal: Int
    static func keep(_ index: Int) -> Self { .init(kind: .retained, fromB: false, ordinal: index) }
    static func copyA(_ index: Int) -> Self { .init(kind: .inserted, fromB: false, ordinal: index) }
    static func copyB(_ index: Int, kind: PageMappingKind = .inserted) -> Self { .init(kind: kind, fromB: true, ordinal: index) }
    static let unchanged: [Self] = [.keep(0), .keep(1), .keep(2), .keep(3)]
}

nonisolated enum T048Wire {
    static func id(_ number: Int) -> UUID { UUID(uuidString: String(format: "48000000-0000-0000-0000-%012d", number))! }
    static let aBinding = OperationSourceBinding(sessionID: .init(rawValue: id(1)), revisionID: .init(rawValue: id(11)))
    static let bBinding = OperationSourceBinding(sessionID: .init(rawValue: id(2)), revisionID: .init(rawValue: id(12)))
    static let aIDs = (101...104).map { PageID(rawValue: id($0)) }, bIDs = (201...202).map { PageID(rawValue: id($0)) }
    static func a(_ indices: [Int]) -> PageSelection { .init(source: aBinding, range: .init(pageIDs: indices.map { aIDs[$0] })) }
    static func b(_ indices: [Int]) -> PageSelection { .init(source: bBinding, range: .init(pageIDs: indices.map { bIDs[$0] })) }
    static let reorder = PageCommand.reorder(selection: a([2, 0, 3, 1]))
    static func usesB(_ command: PageCommand) -> Bool {
        if case .move = command { return true }
        return command.selections.contains { $0.source == bBinding }
    }
    static func hash(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
    static func object<T: Encodable>(_ value: T) throws -> Any { try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) }
    static func dictionary<T: Encodable>(_ value: T) throws -> [String: Any] { try XCTUnwrap(object(value) as? [String: Any]) }
    static func catalog(_ sources: [WorkerSourceDescriptor]) -> [PageMappingSource] {
        sources.map { .init(binding: .init(sessionID: $0.sessionID, revisionID: $0.revision.revisionID), identity: $0.identity,
                            pageIDs: $0.sessionID == aBinding.sessionID ? aIDs : bIDs, selectedPageIDs: nil) }
    }
    static func descriptors(_ bytes: [Data], identities: [Data]) -> [WorkerSourceDescriptor] {
        zip(bytes, identities).enumerated().map { index, pair in
            let binding = index == 0 ? aBinding : bBinding, digest = hash(pair.0)
            return .init(operationID: id(301), sessionID: binding.sessionID,
                revision: .init(revisionID: binding.revisionID, contentHash: digest),
                identity: .init(resourceIdentifier: pair.1, contentHash: digest), byteCount: Int64(pair.0.count))
        }
    }
    static func proposal(_ command: PageCommand, descriptors supplied: [WorkerSourceDescriptor]? = nil,
                         stage suppliedStage: WorkerStageDescriptor? = nil) throws -> [String: Any] {
        let bytes = usesB(command) ? [T048SyntheticPDF.pdf(T048SyntheticPDF.a), T048SyntheticPDF.pdf(T048SyntheticPDF.b)] : [T048SyntheticPDF.pdf(T048SyntheticPDF.a)]
        let sources = supplied ?? descriptors(bytes, identities: bytes.indices.map { Data(repeating: UInt8($0 + 1), count: 16) })
        let stage = suppliedStage ?? WorkerStageDescriptor(stageID: id(302), resourceIdentifier: Data(repeating: 9, count: 16), byteLimit: WorkerTransportCodec.maximumStageBytes)
        let legacy = OperationRequest(operationID: id(301), sessionID: aBinding.sessionID, expectedRevisionID: aBinding.revisionID,
            command: .foundationRoundTrip(regenerating: .init(pageIDs: aIDs)), idempotencyKey: id(401))
        let controlTransport = WorkerTransportRequest(schemaVersion: 1, operation: legacy, sources: [sources[0]], stage: stage)
        let control = FoundationStageRequest(transport: controlTransport, manifest: .init(pageIDs: aIDs), phase: .roundTrip)
        let admittedControl = try WorkerTransportCodec.decode(FoundationStageRequest.self, JSONEncoder().encode(control))
        XCTAssertEqual(admittedControl, control)
        let operation = OperationRequest(operationID: id(301), sessionID: aBinding.sessionID, expectedRevisionID: aBinding.revisionID,
            command: .pages(command: command), idempotencyKey: id(401), additionalSources: usesB(command) ? [bBinding] : [])
        try operation.validate() // T047 must already admit the literal intent.
        let transport = WorkerTransportRequest(schemaVersion: 1, operation: operation, sources: sources, stage: stage)
        try WorkerTransportCodec.validate(transport)
        var root = try dictionary(control)
        root["transport"] = try object(transport)
        root["phase"] = "pageTransform" // Proposed NEW phase; no absent Swift enum case is referenced.
        root["pageTransform"] = ["sources": try object(catalog(sources))]
        return root
    }
    static func decode(_ root: [String: Any]) throws -> FoundationStageRequest {
        let bytes = try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
        // BASELINE FIRST FAILURE: real closed decoder rejects new key/phase.
        let actual = try WorkerTransportCodec.decode(FoundationStageRequest.self, bytes)
        try actual.validate()
        let roundTrip = try JSONSerialization.data(withJSONObject: object(actual), options: [.sortedKeys])
        XCTAssertEqual(roundTrip, bytes, "New page fields must survive production decoding, not be ignored")
        XCTAssertNil(actual.transport.operation.outputIntent)
        XCTAssertNil(actual.transport.operation.consentReceipt)
        return actual
    }
    static func admit(_ command: PageCommand) throws -> FoundationStageRequest { try decode(proposal(command)) }

    /// Assertion-only view of an ACTUAL production reply, after its production
    /// decode/validate. No local result decoder manufactures mapping or bytes.
    static func outputs(_ reply: FoundationStageReply) throws -> [(bytes: Data, mapping: PageMapping)] {
        let root = try dictionary(reply), payload = try XCTUnwrap(root["pageTransform"] as? [String: Any])
        XCTAssertEqual(Set(payload.keys), ["outputs"])
        let values = try XCTUnwrap(payload["outputs"] as? [[String: Any]])
        return try values.map { value in
            XCTAssertEqual(Set(value.keys), ["bytes", "mapping"])
            let bytes = try XCTUnwrap(Data(base64Encoded: XCTUnwrap(value["bytes"] as? String)))
            let mapping = try PageOperationCodec.decode(PageMapping.self,
                from: JSONSerialization.data(withJSONObject: XCTUnwrap(value["mapping"])))
            return (bytes, mapping)
        }
    }
    static func assertMapping(_ mapping: PageMapping, expected: [T048Row], catalog: [PageMappingSource]) throws {
        try mapping.validate()
        XCTAssertEqual(mapping.destination.sessionID, aBinding.sessionID)
        XCTAssertEqual(mapping.destination.baseRevisionID, aBinding.revisionID)
        XCTAssertNotEqual(mapping.destination.newRevisionID, aBinding.revisionID)
        XCTAssertEqual(mapping.rows.count, expected.count)
        let expectedSources = catalog.map { source in
            let selected = expected.filter { $0.kind != .retained && ($0.fromB ? bBinding : aBinding) == source.binding }
                .map { ($0.fromB ? bIDs : aIDs)[$0.ordinal] }
            return PageMappingSource(binding: source.binding, identity: source.identity, pageIDs: source.pageIDs,
                                     selectedPageIDs: selected.isEmpty ? nil : selected)
        }
        try mapping.validate(sources: expectedSources)
        XCTAssertEqual(mapping.orderedDestinationPageIDs, mapping.rows.map(\.destinationPageID))
        XCTAssertEqual(Set(mapping.orderedDestinationPageIDs).count, expected.count)
        let oldIDs = Set(aIDs + bIDs)
        var occurrence: [OperationSourceBinding: Int] = [:]
        for (row, literal) in zip(mapping.rows, expected) {
            let source = literal.fromB ? bBinding : aBinding, page = (literal.fromB ? bIDs : aIDs)[literal.ordinal]
            XCTAssertEqual(row.kind, literal.kind); XCTAssertEqual(row.source, source); XCTAssertEqual(row.sourcePageID, page)
            XCTAssertEqual(row.sourceHash, catalog.first { $0.binding == source }?.identity.contentHash)
            if literal.kind == .retained {
                XCTAssertEqual(row.destinationPageID, page); XCTAssertEqual(row.sourceOrdinal, literal.ordinal); XCTAssertNil(row.selectionIndex)
            } else {
                XCTAssertFalse(oldIDs.contains(row.destinationPageID)); XCTAssertNil(row.sourceOrdinal)
                XCTAssertEqual(row.selectionIndex, occurrence[source, default: 0]); occurrence[source, default: 0] += 1
            }
        }
    }
}

nonisolated struct T048Files: Sendable {
    let root: URL
    let originals: [Data]
    let sources: [FileHandle]
    let stage: FileHandle
    let descriptors: [WorkerSourceDescriptor]
    let stageDescriptor: WorkerStageDescriptor
    static func identity(_ fd: Int32) throws -> Data {
        var value = stat()
        guard fstat(fd, &value) == 0 else { throw OperationError(code: .verificationFailed) }
        return Data([UInt64(UInt32(bitPattern: value.st_dev)), UInt64(value.st_ino)].flatMap { word in
            (0..<8).reversed().map { UInt8(truncatingIfNeeded: word >> ($0 * 8)) }
        })
    }
    static func make(a: Data, usesB: Bool) throws -> Self {
        let root = try physicalTestTemporaryDirectory().appendingPathComponent("T048-owned-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let originals = usesB ? [a, T048SyntheticPDF.pdf(T048SyntheticPDF.b)] : [a]
        var handles: [FileHandle] = [], stageHandle: FileHandle?
        do {
            for (index, bytes) in originals.enumerated() {
                let url = root.appendingPathComponent("source-\(index).pdf")
                guard FileManager.default.createFile(atPath: url.path, contents: bytes, attributes: [.posixPermissions: 0o600]) else { throw OperationError(code: .verificationFailed) }
                let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
                guard fd >= 0 else { throw OperationError(code: .verificationFailed) }
                handles.append(FileHandle(fileDescriptor: fd, closeOnDealloc: false))
            }
            let fd = Darwin.open(root.appendingPathComponent("private-stage.pdf").path, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { throw OperationError(code: .verificationFailed) }
            let stage = FileHandle(fileDescriptor: fd, closeOnDealloc: false); stageHandle = stage
            return Self(root: root, originals: originals, sources: handles, stage: stage,
                descriptors: T048Wire.descriptors(originals, identities: try handles.map { try identity($0.fileDescriptor) }),
                stageDescriptor: .init(stageID: T048Wire.id(302), resourceIdentifier: try identity(fd), byteLimit: WorkerTransportCodec.maximumStageBytes))
        } catch {
            for handle in handles { try? handle.close() }; try? stageHandle?.close()
            try? FileManager.default.removeItem(at: root); throw error
        }
    }
    func changeA() throws { var changed = originals[0]; changed.append(10); try changed.write(to: root.appendingPathComponent("source-0.pdf")) }
    func stageBytes() throws -> Data { try Data(contentsOf: root.appendingPathComponent("private-stage.pdf")) }
    func finish(changed: Bool) throws {
        defer { for handle in sources { try? handle.close() }; try? stage.close() }
        for (index, original) in originals.enumerated() {
            var expected = original; if changed && index == 0 { expected.append(10) }
            let actual = try Data(contentsOf: root.appendingPathComponent("source-\(index).pdf"))
            XCTAssertEqual(actual, expected, "Selected originals must remain exact")
        }
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: root.path)),
            Set(originals.indices.map { "source-\($0).pdf" } + ["private-stage.pdf"]), "No public output, journal, backup or broker artifacts")
        try FileManager.default.removeItem(at: root)
    }
}

private nonisolated enum T048NativeAssert {
    static func rect(_ endpoints: [Int]) -> CGRect {
        CGRect(x: Double(endpoints[0]), y: Double(endpoints[1]),
               width: Double(endpoints[2] - endpoints[0]), height: Double(endpoints[3] - endpoints[1]))
    }
    static func raster(_ page: CGPDFPage) throws -> Data {
        var bytes = Data(count: 160 * 160 * 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: 160, height: 160, bitsPerComponent: 8,
                bytesPerRow: 640, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 160, height: 160))
            context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: 160, height: 160), rotate: 0, preserveAspectRatio: true))
            context.drawPDFPage(page)
        }
        return bytes
    }
    static func pdf(_ bytes: Data, pages: [T048SyntheticPDF.Page]) throws {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        // The current bridge is used only for observation, never as a fake page author.
        let facts = try LDUPdfNativeStage.inspect(bytes, password: nil)
        XCTAssertEqual((facts["pageCount"] as? NSNumber)?.intValue, pages.count)
        let actual = try XCTUnwrap(PDFDocument(data: bytes))
        let reference = try XCTUnwrap(PDFDocument(data: T048SyntheticPDF.pdf(pages)))
        XCTAssertEqual(actual.pageCount, pages.count)
        for (index, expected) in pages.enumerated() {
            let page = try XCTUnwrap(actual.page(at: index)), referencePage = try XCTUnwrap(reference.page(at: index))
            XCTAssertEqual((page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines), expected.label)
            XCTAssertEqual(page.bounds(for: .mediaBox), rect(expected.media)); XCTAssertEqual(page.bounds(for: .cropBox), rect(expected.crop))
            XCTAssertEqual((page.rotation % 360 + 360) % 360, expected.rotation)
            XCTAssertEqual(try raster(XCTUnwrap(page.pageRef)), try raster(XCTUnwrap(referencePage.pageRef)), "Literal content/geometry reference, independent of mapping")
        }
    }
    static func rich(_ bytes: Data) throws {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        let document = try XCTUnwrap(PDFDocument(data: bytes))
        XCTAssertEqual(document.pageCount, 4)
        for (index, token) in ["T048 A3", "T048 A1", "T048 A4", "T048 A2"].enumerated() {
            XCTAssertEqual(document.page(at: index)?.string?.trimmingCharacters(in: .whitespacesAndNewlines), token)
        }
        let outline = try XCTUnwrap(document.outlineRoot?.child(at: 0))
        XCTAssertEqual(outline.label, "T048 A2 OUTLINE")
        XCTAssertEqual(document.index(for: try XCTUnwrap(outline.destination?.page)), 3)
        let link = try XCTUnwrap(document.page(at: 1)?.annotations.first { $0.type == "Link" })
        XCTAssertEqual(document.index(for: try XCTUnwrap(link.destination?.page)), 3)
        let annotations = try XCTUnwrap(document.page(at: 3)?.annotations)
        let note = try XCTUnwrap(annotations.first { $0.type == "Text" })
        XCTAssertEqual(note.contents, "T048 retained note"); XCTAssertTrue(note.hasAppearanceStream)
        let widget = try XCTUnwrap(annotations.first { $0.type == "Widget" })
        XCTAssertEqual(widget.fieldName, "T048.field"); XCTAssertEqual(widget.widgetStringValue, "kept"); XCTAssertTrue(widget.hasAppearanceStream)
        XCTAssertEqual(note.bounds, CGRect(x: 40, y: 240, width: 20, height: 20))
        XCTAssertEqual(widget.bounds, CGRect(x: 40, y: 270, width: 90, height: 20))
        try richSavedGraph(bytes)
        // These finite controls do not establish arbitrary graph/encoded-stream
        // conservation. Unsupported richer profiles must still block fidelity.
    }

    private static func richSavedGraph(_ bytes: Data) throws {
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        let document = try XCTUnwrap(CGPDFDocument(provider)), catalog = try XCTUnwrap(document.catalog)
        let target = try XCTUnwrap(document.page(at: 4)?.dictionary)
        var form: CGPDFDictionaryRef?, fields: CGPDFArrayRef?, field: CGPDFDictionaryRef?, parent: CGPDFDictionaryRef?
        XCTAssertTrue(CGPDFDictionaryGetDictionary(catalog, "AcroForm", &form))
        XCTAssertTrue(CGPDFDictionaryGetArray(try XCTUnwrap(form), "Fields", &fields))
        XCTAssertEqual(CGPDFArrayGetCount(try XCTUnwrap(fields)), 1)
        XCTAssertTrue(CGPDFArrayGetDictionary(try XCTUnwrap(fields), 0, &field))
        XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(field), "P", &parent))
        XCTAssertEqual(parent, target, "Registered field page reference must be the actual reordered A2")
        var outlines: CGPDFDictionaryRef?, first: CGPDFDictionaryRef?
        XCTAssertTrue(CGPDFDictionaryGetDictionary(catalog, "Outlines", &outlines))
        XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(outlines), "First", &first))
        try fitDestination(XCTUnwrap(first), target: target)
        let linkPage = try XCTUnwrap(document.page(at: 2)?.dictionary)
        var links: CGPDFArrayRef?, link: CGPDFDictionaryRef?
        XCTAssertTrue(CGPDFDictionaryGetArray(linkPage, "Annots", &links))
        XCTAssertEqual(CGPDFArrayGetCount(try XCTUnwrap(links)), 1)
        XCTAssertTrue(CGPDFArrayGetDictionary(try XCTUnwrap(links), 0, &link))
        try fitDestination(XCTUnwrap(link), target: target)
        var annotations: CGPDFArrayRef?
        XCTAssertTrue(CGPDFDictionaryGetArray(target, "Annots", &annotations))
        XCTAssertEqual(CGPDFArrayGetCount(try XCTUnwrap(annotations)), 2)
        for (index, program) in ["q 1 1 0 rg 0 0 20 20 re f Q\n", "BT /F1 12 Tf 2 4 Td (kept) Tj ET\n"].enumerated() {
            var annotation: CGPDFDictionaryRef?, page: CGPDFDictionaryRef?, appearance: CGPDFDictionaryRef?, normal: CGPDFStreamRef?
            XCTAssertTrue(CGPDFArrayGetDictionary(try XCTUnwrap(annotations), index, &annotation))
            XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(annotation), "P", &page)); XCTAssertEqual(page, target)
            if index == 1 { XCTAssertEqual(annotation, field, "Widget must stay registered, not become an orphan") }
            XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(annotation), "AP", &appearance))
            XCTAssertTrue(CGPDFDictionaryGetStream(try XCTUnwrap(appearance), "N", &normal))
            var format = CGPDFDataFormat.raw
            let payload = try XCTUnwrap(CGPDFStreamCopyData(try XCTUnwrap(normal), &format)) as Data
            XCTAssertEqual(payload, Data(program.utf8), "Actual saved appearance program stays exact")
        }
    }
    private static func fitDestination(_ dictionary: CGPDFDictionaryRef, target: CGPDFDictionaryRef) throws {
        var destination: CGPDFArrayRef?, page: CGPDFDictionaryRef?, mode: UnsafePointer<CChar>?
        XCTAssertTrue(CGPDFDictionaryGetArray(dictionary, "Dest", &destination))
        XCTAssertEqual(CGPDFArrayGetCount(try XCTUnwrap(destination)), 2)
        XCTAssertTrue(CGPDFArrayGetDictionary(try XCTUnwrap(destination), 0, &page)); XCTAssertEqual(page, target)
        XCTAssertTrue(CGPDFArrayGetName(try XCTUnwrap(destination), 1, &mode))
        XCTAssertEqual(String(cString: try XCTUnwrap(mode)), "Fit", "Do not invent XYZ coordinates")
    }
}
