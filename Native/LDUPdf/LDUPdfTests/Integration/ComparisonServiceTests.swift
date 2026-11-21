import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// T049 tests first. Only CURRENT compiled types are used. The proposed phase,
/// manifest sideband and result are accessed through JSON, never new Swift API.
/// Positive admission MUST succeed; today's closed schema is intentional RED,
/// not an expected failure and not evidence of native comparison behavior.
@MainActor final class ComparisonServiceTests: XCTestCase {
    func testSelfCompareAdmitsOneSourceAndReturnsUnchangedWithoutStage() async throws {
        let a = try await owned([.init("first"), .init("non-first"), .init("last")])
        try await withClient { client in
            let request = try self.request(a, a)
            XCTAssertEqual(request.transport.sources.count, 1)
            XCTAssertNil(request.transport.operation.additionalSources)
            XCTAssertFalse(request.phase.requiresStage)
            let result = try await self.compare(request, files: [a], client: client)
            self.assertRows(result, kinds: [.unchanged, .unchanged, .unchanged],
                left: a.manifest.pageIDs.map(Optional.some), right: a.manifest.pageIDs.map(Optional.some))
            XCTAssertEqual(result.left, result.right)
        }
    }

    func testIdenticalDistinctSourcesKeepBothExactProvenancesAndDisclosures() async throws {
        let a = try await owned([.init("alpha"), .init("beta"), .init("omega")])
        let b = try await owned(bytes: a.bytes, pages: a.pages)
        XCTAssertEqual(a.bytes, b.bytes)
        XCTAssertNotEqual(a.binding, b.binding)
        XCTAssertNotEqual(a.identity.resourceIdentifier, b.identity.resourceIdentifier)
        try await withClient { client in
            let request = try self.request(a, b)
            XCTAssertEqual(request.transport.operation.additionalSources, [b.binding])
            XCTAssertEqual(request.transport.sources.map(\.sessionID), [a.binding.sessionID, b.binding.sessionID])
            let result = try await self.compare(request, files: [a, b], client: client)
            self.assertRows(result, kinds: [.unchanged, .unchanged, .unchanged],
                left: a.manifest.pageIDs.map(Optional.some), right: b.manifest.pageIDs.map(Optional.some))
            XCTAssertEqual(result.alignment, .pageTextRenderHeuristic)
            XCTAssertEqual(Set(result.limitations), Set(CompareLimitation.allCases))
            XCTAssertEqual(result.limitations.count, 4)
        }
    }

    func testLiteralTextEditOnSecondPageIsChangedWithCropSpaceBounds() async throws {
        let a = try await owned([.init("anchor start"), .init("amount 100"), .init("anchor end")])
        let b = try await owned([.init("anchor start"), .init("amount 900"), .init("anchor end")])
        let old = try await a.observation(1), new = try await b.observation(1)
        XCTAssertNotEqual(old.utf16, new.utf16); XCTAssertNotEqual(old.rasterHash, new.rasterHash)
        guard old.utf16 != new.utf16, old.rasterHash != new.rasterHash else {
            throw OperationError(code: .verificationFailed)
        }
        try await withClient { client in
            let result = try await self.compare(self.request(a, b), files: [a, b], client: client)
            self.assertRows(result, kinds: [.unchanged, .changed, .unchanged],
                left: a.manifest.pageIDs.map(Optional.some), right: b.manifest.pageIDs.map(Optional.some))
            XCTAssertFalse(result.pages[1].leftBounds.isEmpty)
            XCTAssertFalse(result.pages[1].rightBounds.isEmpty)
        }
    }

    func testRenderOnlyVectorEditOnSecondPageCannotBeHiddenByEqualText() async throws {
        let a = try await owned([.init("start"), .init("same literal", vector: "1 0 0"), .init("end")])
        let b = try await owned([.init("start"), .init("same literal", vector: "0 0 1"), .init("end")])
        try await renderOnly(a, b)
    }

    func testRenderOnlyImageEditOnSecondPageCannotBeHiddenByEqualText() async throws {
        let a = try await owned([.init("start"), .init("same literal", image: "FF0000"), .init("end")])
        let b = try await owned([.init("start"), .init("same literal", image: "0000FF"), .init("end")])
        try await renderOnly(a, b)
    }

    func testInsertedMiddlePageAlignsLaterAnchorsInsteadOfZippingOrdinals() async throws {
        let a = try await owned([.init("alpha anchor"), .init("beta anchor"), .init("omega anchor")])
        let b = try await owned([.init("alpha anchor"), .init("new middle page"), .init("beta anchor"), .init("omega anchor")])
        try await withClient { client in
            let result = try await self.compare(self.request(a, b), files: [a, b], client: client)
            self.assertRows(result, kinds: [.unchanged, .inserted, .unchanged, .unchanged],
                left: [a.id(0), nil, a.id(1), a.id(2)], right: [b.id(0), b.id(1), b.id(2), b.id(3)])
        }
    }

    func testDeletedMiddlePageAlignsLaterAnchorsInsteadOfZippingOrdinals() async throws {
        let a = try await owned([.init("alpha anchor"), .init("removed middle page"), .init("beta anchor"), .init("omega anchor")])
        let b = try await owned([.init("alpha anchor"), .init("beta anchor"), .init("omega anchor")])
        try await withClient { client in
            let result = try await self.compare(self.request(a, b), files: [a, b], client: client)
            self.assertRows(result, kinds: [.unchanged, .deleted, .unchanged, .unchanged],
                left: [a.id(0), a.id(1), a.id(2), a.id(3)], right: [b.id(0), nil, b.id(1), b.id(2)])
        }
    }

    func testAmbiguousRepeatedPagesHaveStableCompleteOrderAndHeuristicLabel() async throws {
        let a = try await owned([.init("start anchor"), .init("repeat"), .init("repeat"), .init("end anchor")])
        let b = try await owned([.init("start anchor"), .init("repeat"), .init("end anchor")])
        try await withClient { client in
            let first = try await self.compare(self.request(a, b), files: [a, b], client: client)
            let second = try await self.compare(self.request(a, b), files: [a, b], client: client)
            XCTAssertEqual(first, second, "Tie resolution must not depend on operation UUID or dictionary iteration")
            XCTAssertEqual(first.pages.count, 4)
            XCTAssertEqual(first.pages.first?.leftPageID, a.id(0)); XCTAssertEqual(first.pages.first?.rightPageID, b.id(0))
            XCTAssertEqual(first.pages.last?.leftPageID, a.id(3)); XCTAssertEqual(first.pages.last?.rightPageID, b.id(2))
            XCTAssertEqual(first.pages.filter { $0.kind == .unchanged }.count, 3)
            let removed = first.pages.filter { $0.kind == .deleted }
            XCTAssertEqual(removed.count, 1)
            XCTAssertTrue([a.id(1), a.id(2)].contains(try XCTUnwrap(removed.first?.leftPageID)))
            XCTAssertNil(removed.first?.rightPageID)
            XCTAssertTrue(first.limitations.contains(.heuristicAlignment))
            // Either repeated occurrence may be chosen. This is a deterministic
            // heuristic, not proof of the author's intended deletion.
        }
    }

    func testCropAndRotationDifferencesKeepUnrotatedNonzeroCropGeometry() async throws {
        let crop = PDFRect(x: 40, y: 50, width: 500, height: 680)
        let a = try await owned([.init("anchor"), .init("geometry", crop: crop, rotation: 90)])
        let rotated = try await owned([.init("anchor"), .init("geometry", crop: crop, rotation: 270)])
        let cropped = try await owned([.init("anchor"), .init("geometry", crop: .init(x: 60, y: 70, width: 460, height: 640), rotation: 90)])
        try await withClient { client in
            for b in [rotated, cropped] {
                let result = try await self.compare(self.request(a, b), files: [a, b], client: client)
                self.assertRows(result, kinds: [.unchanged, .changed],
                    left: [a.id(0), a.id(1)], right: [b.id(0), b.id(1)])
                XCTAssertEqual(result.left.pages[1].geometry.cropBox, crop)
                XCTAssertEqual(result.left.pages[1].geometry.rotationDegrees, 90)
                XCTAssertEqual(result.right.pages[1].geometry, b.pages[1].geometry)
                XCTAssertFalse(result.pages[1].leftBounds.isEmpty); XCTAssertFalse(result.pages[1].rightBounds.isEmpty)
            }
        }
    }

    func testExactUTF16DifferenceSurvivesIdenticalGlyphAndRenderedAppearance() async throws {
        // Same Helvetica eacute glyph and placement; only ToUnicode differs.
        // Swift String == would treat these canonically equivalent values alike.
        let a = try await owned([.init("anchor"), .init("\u{00E9}", unicodeGlyph: true)])
        let b = try await owned([.init("anchor"), .init("e\u{0301}", unicodeGlyph: true)])
        let old = try await a.observation(1), new = try await b.observation(1)
        XCTAssertEqual(old.utf16, [0x00E9]); XCTAssertEqual(new.utf16, [0x0065, 0x0301])
        XCTAssertNotEqual(old.utf16, new.utf16); XCTAssertEqual(old.rasterHash, new.rasterHash)
        guard old.utf16 == [0x00E9], new.utf16 == [0x0065, 0x0301], old.rasterHash == new.rasterHash else {
            throw OperationError(code: .verificationFailed)
        }
        try await withClient { client in
            let result = try await self.compare(self.request(a, b), files: [a, b], client: client)
            self.assertRows(result, kinds: [.unchanged, .changed], left: [a.id(0), a.id(1)], right: [b.id(0), b.id(1)])
            XCTAssertTrue(result.limitations.contains(.textExtractionCoverage))
            XCTAssertTrue(result.limitations.contains(.noSemanticInference))
        }
    }

    func testTransportSourceOrderAndRevisionMismatchesRefuseAfterPositiveControl() async throws {
        let a = try await owned([.init("left"), .init("left second")])
        let b = try await owned([.init("right"), .init("right second")])
        let wire = try comparisonWire(a, b)
        // Prevent unknown compare schema from satisfying a negative case.
        _ = try decodeRequest(wire)
        for path in [["transport", "sources", "0", "operationID"],
                     ["transport", "sources", "1", "sessionID", "rawValue"],
                     ["transport", "sources", "1", "revision", "revisionID", "rawValue"]] {
            let bad = try T049JSON.replacing(wire, path: path, value: UUID().uuidString)
            XCTAssertThrowsError(try self.decodeRequest(bad)) {
                XCTAssertEqual(($0 as? OperationError)?.code, .revisionConflict)
            }
        }
        let sources = try T049JSON.value(wire, path: ["transport", "sources"]) as? [Any]
        let reversed = Array(try XCTUnwrap(sources).reversed())
        XCTAssertThrowsError(try decodeRequest(T049JSON.replacing(wire, path: ["transport", "sources"], value: reversed))) {
            XCTAssertEqual(($0 as? OperationError)?.code, .revisionConflict)
        }
        try await withClient { client in
            let admitted = try self.decodeRequest(wire)
            // Valid metadata paired with wrong physical handle must not compare.
            try await self.refuses(.sourceChanged, admitted, files: [b, a], client: client)
        }
    }

    func testExactDescriptorHashIdentityAndByteCountAreRecheckedForEachSource() async throws {
        let a = try await owned([.init("left"), .init("left second")])
        let b = try await owned([.init("right"), .init("right second")])
        let wire = try comparisonWire(a, b)
        _ = try decodeRequest(wire)
        try await withClient { client in
            for index in ["0", "1"] {
                var badHash = try T049JSON.replacing(wire, path: ["transport", "sources", index, "revision", "contentHash"],
                    value: String(repeating: "0", count: 64))
                badHash = try T049JSON.replacing(badHash, path: ["transport", "sources", index, "identity", "contentHash"],
                    value: String(repeating: "0", count: 64))
                try await self.refuses(.sourceChanged, self.decodeRequest(badHash), files: [a, b], client: client)
                let badIdentity = try T049JSON.replacing(wire, path: ["transport", "sources", index, "identity", "resourceIdentifier"],
                    value: Data(repeating: 0, count: 16).base64EncodedString())
                try await self.refuses(.sourceChanged, self.decodeRequest(badIdentity), files: [a, b], client: client)
                let count = index == "0" ? a.bytes.count : b.bytes.count
                let badCount = try T049JSON.replacing(wire, path: ["transport", "sources", index, "byteCount"], value: count + 1)
                try await self.refuses(.sourceChanged, self.decodeRequest(badCount), files: [a, b], client: client)
            }
        }
    }

    func testManifestCountPrimaryAgreementAndActualPDFPageCountAreRequired() async throws {
        let a = try await owned([.init("left"), .init("left second")])
        let b = try await owned([.init("right"), .init("right second"), .init("right third")])
        let wire = try comparisonWire(a, b)
        _ = try decodeRequest(wire)
        for sideband in [[], [a.manifest], [a.manifest, b.manifest, a.manifest]] as [[PageManifest]] {
            let bad = try T049JSON.replacing(wire, path: ["comparisonManifests"], value: T049JSON.object(sideband))
            XCTAssertThrowsError(try decodeRequest(bad))
        }
        let disagree = PageManifest(pageIDs: [PageID(rawValue: UUID()), PageID(rawValue: UUID())])
        let badPrimary = try T049JSON.replacing(wire, path: ["manifest"], value: T049JSON.object(disagree))
        XCTAssertThrowsError(try decodeRequest(badPrimary))
        try await withClient { client in
            let short = PageManifest(pageIDs: Array(b.manifest.pageIDs.prefix(2)))
            let badCount = try T049JSON.replacing(wire, path: ["comparisonManifests"], value: T049JSON.object([a.manifest, short]))
            try await self.refuses(.verificationFailed, self.decodeRequest(badCount), files: [a, b], client: client)
        }
    }

    func testUnusedThirdSourceBindingCannotExpandCompareAuthority() async throws {
        let a = try await owned([.init("left")]), b = try await owned([.init("right")])
        let c = try await owned([.init("unselected third input")])
        let wire = try comparisonWire(a, b)
        let admitted = try decodeRequest(wire)
        let operationID = admitted.transport.operation.operationID
        var bad = try T049JSON.replacing(wire, path: ["transport", "operation", "additionalSources"],
            value: T049JSON.object([b.binding, c.binding]))
        bad = try T049JSON.replacing(bad, path: ["transport", "sources"],
            value: T049JSON.object([a, b, c].map { $0.transportSource(operationID) }))
        bad = try T049JSON.replacing(bad, path: ["comparisonManifests"], value: T049JSON.object([a.manifest, b.manifest, c.manifest]))
        // This is legitimate generic multi-source metadata, but compare must
        // admit exactly its two command bindings and no unrelated capability.
        let generic = try T049JSON.value(bad, path: ["transport"])
        _ = try WorkerTransportCodec.decodeRequest(JSONSerialization.data(withJSONObject: generic))
        XCTAssertThrowsError(try decodeRequest(bad)) {
            XCTAssertEqual(($0 as? OperationError)?.code, .unsupportedContent)
        }
    }

    func testReplyRejectsChangedProvenanceManifestGeometryAndMissingLimitations() async throws {
        let a = try await owned([.init("start"), .init("second")])
        let b = try await owned(bytes: a.bytes, pages: a.pages)
        try await withClient { client in
            let request = try self.request(a, b)
            let reply = try await self.reply(request, files: [a, b], client: client)
            _ = try self.result(reply, request: request, left: a, right: b)
            let wire = try JSONEncoder().encode(reply)
            let mutants: [([String], Any)] = [
                (["comparison", "left", "binding", "revisionID", "rawValue"], UUID().uuidString),
                (["comparison", "right", "identity", "contentHash"], String(repeating: "0", count: 64)),
                (["comparison", "right", "identity", "resourceIdentifier"], Data(repeating: 0, count: 16).base64EncodedString()),
                (["comparison", "left", "pages", "1", "pageID", "rawValue"], UUID().uuidString),
                (["comparison", "right", "pages", "1", "geometry", "rotationDegrees"], 90),
                (["comparison", "limitations"], ["heuristicAlignment"]),
                (["comparison", "semanticEquivalent"], true)
            ]
            for (path, value) in mutants {
                let bad = try T049JSON.replacing(wire, path: path, value: value)
                XCTAssertThrowsError(try FoundationStageReply.decode(bad, for: request), "Reject unbound or misleading comparison payload")
            }
            let absent = try T049JSON.removing(wire, key: "comparison")
            XCTAssertThrowsError(try FoundationStageReply.decode(absent, for: request))
        }
    }

    func testCompareSidebandsRemainClosedAndRejectNullsAndUnrelatedPhases() async throws {
        let a = try await owned([.init("first"), .init("second")])
        let wire = try comparisonWire(a, a)
        _ = try decodeRequest(wire)
        let mutants: [([String], Any)] = [
            (["comparisonManifests"], NSNull()),
            (["comparisonManifests", "0", "pageIDs"], []),
            (["comparisonManifests", "0", "pageIDs"], try T049JSON.object([a.id(0), a.id(0)])),
            (["comparisonManifests", "0", "untrustedExtra"], true),
            (["readerBookmarks"], []), (["readerRender"], [:]),
            (["consent"], NSNull()), (["phase"], "inspect")
        ]
        for (path, value) in mutants {
            XCTAssertThrowsError(try decodeRequest(T049JSON.replacing(wire, path: path, value: value)))
        }
        // A fully valid CURRENT inspect request is a control for phase closure.
        let op = OperationRequest(operationID: UUID(), sessionID: a.binding.sessionID,
            expectedRevisionID: a.binding.revisionID,
            command: .foundationRoundTrip(regenerating: .init(pageIDs: a.manifest.pageIDs)), idempotencyKey: UUID())
        let transport = WorkerTransportRequest(schemaVersion: 1, operation: op, sources: [a.transportSource(op.operationID)],
            stage: .init(stageID: UUID(), resourceIdentifier: Data(repeating: 0xA9, count: 16), byteLimit: 1))
        let inspect = FoundationStageRequest(transport: transport, manifest: a.manifest, phase: .inspect)
        try inspect.validate()
        let inspectWire = try JSONEncoder().encode(inspect)
        _ = try decodeRequest(inspectWire)
        let unrelated = try T049JSON.replacing(inspectWire, path: ["comparisonManifests"], value: T049JSON.object([a.manifest]))
        XCTAssertThrowsError(try decodeRequest(unrelated))
    }

    func testInvalidLockedAndWrongPasswordInputsReturnNoComparisonOrStage() async throws {
        let valid = try await owned([.init("first"), .init("second")])
        let invalid = try await owned(bytes: Data("not a PDF\n".utf8), pages: valid.pages, qualify: false)
        let encrypted = try await T049PDF.protected(valid.bytes, allowCopy: true)
        let locked = try await owned(bytes: encrypted.bytes, pages: valid.pages, qualify: false)
        try await withClient { client in
            // Each malformed/protected input is second, so inspecting only the
            // primary descriptor cannot accidentally satisfy these assertions.
            try await self.refuses(.invalidPDF, self.request(valid, invalid), files: [valid, invalid], client: client)
            try await self.refuses(.passwordRequired, self.request(valid, locked), files: [valid, locked], client: client)
            let wrong = try EphemeralPDFCredential(password: UUID().uuidString)
            try await self.refuses(.authenticationFailed, self.request(locked, locked), files: [locked], client: client, credential: wrong)
        }
    }

    func testAuthoredCopyDenialBlocksUserAndOwnerOnEitherSide() async throws {
        let plain = try await owned([.init("first"), .init("second")])
        let protected = try await T049PDF.protected(plain.bytes, allowCopy: false)
        let denied = try await owned(bytes: protected.bytes, pages: plain.pages, qualify: false)
        try await withClient { client in
            for secret in [protected.user, protected.owner] {
                for files in [[plain, denied], [denied, plain]] {
                    try await self.refuses(.permissionDenied, self.request(files[0], files[1]),
                        files: files, client: client, credential: secret)
                }
            }
        }
    }

    func testCopyAllowedEncryptedSelfCompareKeepsOriginalEncryptedBytes() async throws {
        let plain = try await owned([.init("first"), .init("second")])
        let protected = try await T049PDF.protected(plain.bytes, allowCopy: true)
        let encrypted = try await owned(bytes: protected.bytes, pages: plain.pages, qualify: false)
        try await withClient { client in
            for secret in [protected.user, protected.owner] {
                let request = try self.request(encrypted, encrypted)
                let reply = try await self.reply(request, files: [encrypted], client: client, credential: secret)
                let result = try self.result(reply, request: request, left: encrypted, right: encrypted)
                self.assertRows(result, kinds: [.unchanged, .unchanged],
                    left: [encrypted.id(0), encrypted.id(1)], right: [encrypted.id(0), encrypted.id(1)])
            }
        }
    }

    func testCopyAllowedEncryptedPlainPairsSucceedInBothOrdersAndRoles() async throws {
        let plain = try await owned([.init("first"), .init("second")])
        let protected = try await T049PDF.protected(plain.bytes, allowCopy: true)
        let encrypted = try await owned(bytes: protected.bytes, pages: plain.pages, qualify: false)
        try await withClient { client in
            for secret in [protected.user, protected.owner] {
                for files in [[plain, encrypted], [encrypted, plain]] {
                    let request = try self.request(files[0], files[1])
                    let reply = try await self.reply(request, files: files, client: client, credential: secret)
                    let result = try self.result(reply, request: request, left: files[0], right: files[1])
                    self.assertRows(result, kinds: [.unchanged, .unchanged],
                        left: files[0].manifest.pageIDs.map(Optional.some), right: files[1].manifest.pageIDs.map(Optional.some))
                }
            }
        }
    }

    func testPageAndWireBudgetsRefuseBeforeUnboundedComparison() async throws {
        let a = try await owned([.init("small control")])
        _ = try request(a, a) // Valid admission control precedes negative cases.
        let many = try await owned(Array(repeating: T049Page("bounded page"), count: 1_001))
        try await withClient { client in
            // Candidate service ceiling is <=1,000 pages/source, matching the
            // current foundation reader. Decoder or worker may enforce it.
            do {
                let request = try self.request(many, many)
                try await self.refuses(.resourceLimit, request, files: [many], client: client)
            } catch let error as OperationError { XCTAssertEqual(error.code, .resourceLimit) }
        }
        let oversized = Data(repeating: 0x20, count: WorkerTransportCodec.maximumWireBytes + 1)
        XCTAssertThrowsError(try decodeRequest(oversized)) {
            XCTAssertEqual(($0 as? OperationError)?.code, .resourceLimit)
        }
        var bytes = try comparisonWire(a, a)
        bytes = try T049JSON.replacing(bytes, path: ["transport", "sources", "0", "byteCount"],
            value: WorkerTransportCodec.maximumInputBytes + 1)
        XCTAssertThrowsError(try decodeRequest(bytes)) {
            XCTAssertEqual(($0 as? OperationError)?.code, .resourceLimit)
        }
    }

    func testAlreadyCancelledAdmissionTransfersNoHandlesAndDoesNotWrite() async throws {
        let a = try await owned([.init("first"), .init("second")])
        let b = try await owned(bytes: a.bytes, pages: a.pages)
        let request = try self.request(a, b)
        try await withClient { client in
            let pending = Task { @MainActor () -> OperationErrorCode? in
                withUnsafeCurrentTask { $0?.cancel() }
                do { _ = try await client.execute(request, credential: nil, sources: [a.source, b.source], stages: []); return nil }
                catch { return (error as? OperationError)?.code }
            }
            let code = await pending.value
            XCTAssertEqual(code, .cancelled); XCTAssertTrue(client.foundationDrained)
            #if DEBUG
            let observation = try client.qualificationSnapshot()
            XCTAssertEqual(observation.submittedJobs, 0); XCTAssertEqual(observation.duplicatedHandleCount, 0)
            XCTAssertEqual(observation.ownedHandleCount, 0)
            #endif
        }
    }

    func testExtractedTextBudgetRefusesOversizedSecondSourceWithoutPartialResult() async throws {
        let a = try await owned([.init("bounded control")])
        _ = try request(a, a)
        let data = try await T049PDF.onLane { T049PDF.textBudgetBytes() }
        // Native fixture precondition, not a service result. All small glyphs
        // fit the crop; actual extraction must exceed the candidate page cap.
        try await T049PDF.onLane {
            let document = try XCTUnwrap(PDFDocument(data: data))
            XCTAssertEqual(document.pageCount, 1); XCTAssertFalse(document.isLocked)
            let page = try XCTUnwrap(document.page(at: 0))
            XCTAssertGreaterThan(page.numberOfCharacters, 1_000_000)
            XCTAssertGreaterThan((page.string ?? "").utf16.count, 1_000_000)
            guard document.pageCount == 1, !document.isLocked, page.numberOfCharacters > 1_000_000,
                  (page.string ?? "").utf16.count > 1_000_000 else { throw OperationError(code: .verificationFailed) }
        }
        let huge = try await owned(bytes: data, pages: [.init("")], qualify: false)
        try await withClient { client in
            // Candidate <=1,000,000 extracted UTF16 units/page follows the
            // existing query budget. Input bytes alone do not bound extraction.
            try await self.refuses(.resourceLimit, self.request(a, huge), files: [a, huge], client: client)
            // Self-comparison must not shortcut extraction admission entirely.
            try await self.refuses(.resourceLimit, self.request(huge, huge), files: [huge], client: client)
        }
    }

    func testAggregateExtractedTextBudgetRefusesManyIndividuallyBoundedPages() async throws {
        let a = try await owned([.init("bounded control")])
        _ = try request(a, a)
        let data = try await T049PDF.onLane { T049PDF.textBudgetBytes(rows: 900, pageCount: 5) }
        try await T049PDF.onLane {
            let document = try XCTUnwrap(PDFDocument(data: data))
            guard !document.isLocked, document.pageCount == 5 else { throw OperationError(code: .verificationFailed) }
            var total = 0
            for index in 0..<5 {
                let page = try XCTUnwrap(document.page(at: index))
                let count = (page.string ?? "").utf16.count
                guard count >= 900_900, count <= 1_000_000 else { throw OperationError(code: .verificationFailed) }
                total += count
            }
            XCTAssertGreaterThan(total, 4_000_000)
            guard total > 4_000_000 else { throw OperationError(code: .verificationFailed) }
        }
        let huge = try await owned(bytes: data, pages: Array(repeating: .init(""), count: 5), qualify: false)
        try await withClient { client in
            // Candidate four-million UTF16 ceiling is across BOTH inputs, not
            // reset for each page/source and not bypassed by self fast paths.
            try await self.refuses(.resourceLimit, self.request(a, huge), files: [a, huge], client: client)
        }
    }

    #if DEBUG
    func testNativeHeldCancellationDrainsBothSourcesBeforeFreshComparison() async throws {
        let a = try await owned([.init("first"), .init("second")])
        let b = try await owned(bytes: a.bytes, pages: a.pages)
        let request = try self.request(a, b)
        try await withClient { client in
            client.armFoundationForQualification(.nativeEntered)
            let pending = Task { @MainActor in
                try await client.execute(request, credential: nil, sources: [a.source, b.source], stages: [])
            }
            do {
                let deadline = ContinuousClock.now.advanced(by: .seconds(6))
                var held: FoundationQualificationObservation?
                while ContinuousClock.now < deadline {
                    do {
                        if let value = try await client.controlFoundationForQualification(request.transport.operation.operationID, action: "observe"),
                           value.phase == .nativeHeld { held = value; break }
                    } catch let error as OperationError where error.code == .resourceLimit { }
                    await Task.yield()
                }
                let native = try XCTUnwrap(held, "Require actual signed-worker native entry, never a timed guess")
                XCTAssertNotEqual(native.processID, getpid()); XCTAssertTrue(native.nativeEntered)
                XCTAssertFalse(native.nativeBalanced); XCTAssertFalse(native.wrote); XCTAssertFalse(client.foundationDrained)
                _ = try await client.controlFoundationForQualification(request.transport.operation.operationID, action: "cancel")
                try await self.release(client, id: request.transport.operation.operationID)
                let cancelled = try await pending.value
                try self.assertClean(cancelled, request: request, count: 2, client: client)
                XCTAssertEqual(cancelled.error?.code, .cancelled)
                XCTAssertNil(try T049JSON.optionalComparison(cancelled))
                let terminal = try XCTUnwrap(client.lastFoundationObservationForQualification)
                XCTAssertTrue(terminal.nativeBalanced); XCTAssertTrue(terminal.cleanupComplete)
                XCTAssertFalse(terminal.wrote); XCTAssertEqual(terminal.closedHandles, 2)
                XCTAssertEqual(terminal.activeNativeJobs, 0)
                _ = try await self.compare(self.request(a, b), files: [a, b], client: client)
            } catch {
                pending.cancel()
                try? await self.release(client, id: request.transport.operation.operationID)
                _ = try? await pending.value
                throw error
            }
        }
    }
    #endif

    func testLegacyReaderDocumentServiceStillRefusesCompareWithoutSessionMutation() async throws {
        let fixture = try await ReaderOwnedFixtures.make()
        addTeardownBlock { try await fixture.finish() }
        let root = fixture.url("T049-legacy-store")
        let store = SessionStore(rootURL: root)
        let service = try ReaderDocumentService(store: store, workspaceURL: root, client: DocumentWorkerClient())
        addTeardownBlock { try await service.finish() }
        let session = try await service.open(.init(id: UUID(), selectedURL: fixture.url("a.pdf"), role: .sourceRead))
        let revision = try XCTUnwrap(session.currentRevisionID)
        let binding = OperationSourceBinding(sessionID: session.sessionID, revisionID: revision)
        let request = OperationRequest(operationID: UUID(), sessionID: session.sessionID, expectedRevisionID: revision,
            command: .compare(left: binding, right: binding, alignment: .pageTextRenderHeuristic), idempotencyKey: UUID())
        var code: OperationErrorCode?
        do { _ = try await service.perform(request, input: .query) }
        catch { code = (error as? OperationError)?.code }
        XCTAssertEqual(code, .unsupportedContent)
        let after = try await store.snapshot(sessionID: session.sessionID)
        XCTAssertEqual(after, session); XCTAssertNil(service.publicationRequiringInspection)
        try await service.close(session: session.sessionID, operationID: UUID())
    }

    func testLegacyPermissionAuthorizerStillRefusesCompareDespiteCopyPermission() async throws {
        let a = try await owned([.init("copy allowed")])
        let wire = try comparisonWire(a, a)
        // Decode only the EXISTING OperationRequest, independent of new phase.
        let operationBytes = try JSONSerialization.data(withJSONObject: T049JSON.value(wire, path: ["transport", "operation"]))
        let operation = try JSONDecoder().decode(OperationRequest.self, from: operationBytes)
        let source = a.transportSource(operation.operationID)
        let permissions = PermissionSnapshot(encrypted: false, locked: false, authenticatedRole: .none,
            canCopy: true, canEdit: true, canAnnotate: true, canFill: true, canSign: true, canPrint: true)
        for presence in [CertificateSignaturePresence.absent, .present] {
            let inspection = PermissionInspection(source: source, permissions: permissions, certificateSignatures: presence)
            XCTAssertThrowsError(try PermissionAuthorizer.warning(for: .copy, request: operation, source: source, inspection: inspection)) {
                XCTAssertEqual(($0 as? OperationError)?.code, .unsupportedContent)
            }
        }
    }

    func testAggregateTextBudgetSpansTwoIndividuallyUnderLimitSources() async throws {
        let data = try await T049PDF.onLane { T049PDF.textBudgetBytes(rows: 700, pageCount: 3) }
        let total = try await T049PDF.onLane { () throws -> Int in
            let document = try XCTUnwrap(PDFDocument(data: data))
            guard document.pageCount == 3, !document.isLocked else { throw OperationError(code: .verificationFailed) }
            var count = 0
            for index in 0..<3 {
                let page = try XCTUnwrap(document.page(at: index))
                let units = (page.string ?? "").utf16.count
                guard units >= 700_700, units <= 1_000_000 else { throw OperationError(code: .verificationFailed) }
                count += units
            }
            guard count <= 4_000_000, count * 2 > 4_000_000 else { throw OperationError(code: .verificationFailed) }
            return count
        }
        XCTAssertLessThanOrEqual(total, 4_000_000)
        XCTAssertGreaterThan(total * 2, 4_000_000)
        let pages = Array(repeating: T049Page(""), count: 3)
        let a = try await owned(bytes: data, pages: pages, qualify: false)
        let b = try await owned(bytes: data, pages: pages, qualify: false)
        try await withClient { client in
            try await self.refuses(.resourceLimit, self.request(a, b), files: [a, b], client: client)
        }
    }

    func testMixedInsertionAndDeletionPreserveBothLaterAnchors() async throws {
        let a = try await owned([.init("A anchor"), .init("B anchor"), .init("C removed"), .init("D anchor")])
        let b = try await owned([.init("A anchor"), .init("X inserted"), .init("B anchor"), .init("D anchor")])
        try await withClient { client in
            let result = try await self.compare(self.request(a, b), files: [a, b], client: client)
            self.assertRows(result, kinds: [.unchanged, .inserted, .unchanged, .deleted, .unchanged],
                left: [a.id(0), nil, a.id(1), a.id(2), a.id(3)],
                right: [b.id(0), b.id(1), b.id(2), nil, b.id(3)])
        }
    }

    func testSavedAppearanceOnlyDifferenceCannotBeLostByContentOnlyRendering() async throws {
        let a = try await owned([.init("anchor"), .init("same page text", savedAppearance: "1 0 0")])
        let b = try await owned([.init("anchor"), .init("same page text", savedAppearance: "0 0 1")])
        // Independent PDFKit annotation render sees saved AP; CG page paint
        // alone deliberately misses it. This calibrates the exact blind spot.
        let hashes = try await T049PDF.onLane { () throws -> [String] in
            try [a.bytes, b.bytes].map { bytes in
                let document = try XCTUnwrap(PDFDocument(data: bytes))
                let page = try XCTUnwrap(document.page(at: 1))
                let annotation = try XCTUnwrap(page.annotations.first)
                XCTAssertEqual(annotation.type, "Square")
                let image = try XCTUnwrap(page.thumbnail(of: CGSize(width: 306, height: 396), for: .cropBox).tiffRepresentation)
                return T049PDF.hash(image)
            }
        }
        XCTAssertNotEqual(hashes[0], hashes[1])
        let first = try await a.observation(1), second = try await b.observation(1)
        XCTAssertEqual(first.utf16, second.utf16)
        XCTAssertEqual(first.rasterHash, second.rasterHash, "Content-only reference is intentionally blind to AP")
        try await withClient { client in
            let result = try await self.compare(self.request(a, b), files: [a, b], client: client)
            self.assertRows(result, kinds: [.unchanged, .changed],
                left: [a.id(0), a.id(1)], right: [b.id(0), b.id(1)])
            XCTAssertFalse(result.pages[1].leftBounds.isEmpty)
            XCTAssertFalse(result.pages[1].rightBounds.isEmpty)
        }
    }

    func testRepeatedBlankPagesKeepDeterministicCompleteCoverage() async throws {
        let a = try await owned([.init("start"), .init(""), .init(""), .init("end")])
        let b = try await owned([.init("start"), .init(""), .init("end")])
        try await withClient { client in
            let first = try await self.compare(self.request(a, b), files: [a, b], client: client)
            let second = try await self.compare(self.request(a, b), files: [a, b], client: client)
            XCTAssertEqual(first, second)
            XCTAssertEqual(first.pages.filter { $0.kind == .deleted }.count, 1)
            XCTAssertEqual(first.pages.filter { $0.kind == .unchanged }.count, 3)
        }
    }

    #if DEBUG
    func testChangedSecondSourceBeforeReturnCannotProduceComparison() async throws {
        let a = try await owned([.init("left"), .init("left second")])
        let b = try await owned([.init("right"), .init("right second")])
        let request = try self.request(a, b)
        try await withClient { client in
            client.armFoundationForQualification(.nativeEntered)
            let pending = Task { @MainActor in
                try await client.execute(request, credential: nil, sources: [a.source, b.source], stages: [])
            }
            do {
                let deadline = ContinuousClock.now.advanced(by: .seconds(6))
                var held = false
                while ContinuousClock.now < deadline {
                    do {
                        if let value = try await client.controlFoundationForQualification(request.transport.operation.operationID, action: "observe"),
                           value.phase == .nativeHeld { held = true; break }
                    } catch let error as OperationError where error.code == .resourceLimit { }
                    await Task.yield()
                }
                guard held else { throw OperationError(code: .verificationFailed) }
                // Test-owned external edit, same inode/size; the worker has
                // already captured both originals. This is not app mutation.
                let externallyChanged = try await T049PDF.onLane { () throws -> Data in
                    let handle = try FileHandle(forWritingTo: b.url)
                    defer { try? handle.close() }
                    var changed = b.bytes
                    changed[changed.count - 2] ^= 1
                    try handle.write(contentsOf: changed)
                    try handle.synchronize()
                    return changed
                }
                try await self.release(client, id: request.transport.operation.operationID)
                let reply = try await pending.value
                try self.assertClean(reply, request: request, count: 2, client: client)
                XCTAssertEqual(reply.error?.code, .sourceChanged)
                XCTAssertNil(try T049JSON.optionalComparison(reply))
                // Audit before restoration so cleanup cannot hide product writes.
                try await T049PDF.onLane {
                    var stamp = stat()
                    guard fstat(b.source.fileDescriptor, &stamp) == 0,
                          UInt64(stamp.st_ino) == b.prepared.fingerprint.identity.fileID,
                          UInt64(UInt32(bitPattern: stamp.st_dev)) == b.prepared.fingerprint.identity.volumeID,
                          try Data(contentsOf: b.url) == externallyChanged else { throw OperationError(code: .verificationFailed) }
                }
                try await T049PDF.restore(b)
                try await a.checkUnchanged(); try await b.checkUnchanged()
            } catch {
                pending.cancel()
                try? await self.release(client, id: request.transport.operation.operationID)
                _ = try? await pending.value
                try await T049PDF.restore(b)
                throw error
            }
        }
    }
    #endif

    #if DEBUG
    func testFinalCloseHoldUnchangedSourcesReturnCompleteComparison() async throws {
        try await finalCloseBoundary(mutationIndex: nil, cancel: false)
    }
    func testFinalCloseHoldChangedLeftSourceRefusesAndDrains() async throws {
        try await finalCloseBoundary(mutationIndex: 0, cancel: false)
    }
    func testFinalCloseHoldChangedRightSourceRefusesAndDrains() async throws {
        try await finalCloseBoundary(mutationIndex: 1, cancel: false)
    }
    func testFinalCloseHoldCancellationSuppressesComparisonAndDrains() async throws {
        try await finalCloseBoundary(mutationIndex: nil, cancel: true)
    }
    private func finalCloseBoundary(mutationIndex: Int?, cancel: Bool) async throws {
        let a = try await owned([.init("first"), .init("second")])
        let b = try await owned(bytes: a.bytes, pages: a.pages)
        let files = [a, b], request = try self.request(a, b)
        try await withClient { client in
            client.armFoundationForQualification(.beforeClose)
            let pending = Task { @MainActor in
                try await client.execute(request, credential: nil, sources: files.map(\.source), stages: [])
            }
            do {
                let deadline = ContinuousClock.now.advanced(by: .seconds(6))
                var held: FoundationQualificationObservation?
                while ContinuousClock.now < deadline {
                    do {
                        if let value = try await client.controlFoundationForQualification(request.transport.operation.operationID, action: "observe"),
                           value.phase == .closeHeld { held = value; break }
                    } catch let error as OperationError where error.code == .resourceLimit { }
                    await Task.yield()
                }
                let observed = try XCTUnwrap(held)
                XCTAssertTrue(observed.nativeEntered); XCTAssertTrue(observed.nativeBalanced)
                XCTAssertFalse(observed.wrote); XCTAssertFalse(client.foundationDrained)
                var changedBytes: Data?
                if let index = mutationIndex {
                    let target = files[index]
                    changedBytes = try await T049PDF.onLane {
                        let writer = try FileHandle(forWritingTo: target.url)
                        defer { try? writer.close() }
                        var changed = target.bytes
                        changed[changed.count - 2] ^= 1
                        try writer.write(contentsOf: changed); try writer.synchronize()
                        return changed
                    }
                }
                if cancel {
                    _ = try await client.controlFoundationForQualification(request.transport.operation.operationID, action: "cancel")
                }
                try await self.release(client, id: request.transport.operation.operationID)
                let reply = try await pending.value
                try self.assertClean(reply, request: request, count: 2, client: client)
                if let index = mutationIndex, let changedBytes {
                    XCTAssertEqual(reply.error?.code, .sourceChanged)
                    XCTAssertNil(try T049JSON.optionalComparison(reply))
                    let target = files[index]
                    try await T049PDF.onLane {
                        var stamp = stat()
                        guard fstat(target.source.fileDescriptor, &stamp) == 0,
                              UInt64(stamp.st_ino) == target.prepared.fingerprint.identity.fileID,
                              UInt64(UInt32(bitPattern: stamp.st_dev)) == target.prepared.fingerprint.identity.volumeID,
                              try Data(contentsOf: target.url) == changedBytes else { throw OperationError(code: .verificationFailed) }
                    }
                    try await T049PDF.restore(target)
                } else if cancel {
                    XCTAssertEqual(reply.error?.code, .cancelled)
                    XCTAssertNil(try T049JSON.optionalComparison(reply))
                } else {
                    XCTAssertNil(reply.error)
                    let value = try self.result(reply, request: request, left: a, right: b)
                    XCTAssertTrue(value.pages.allSatisfy { $0.kind == .unchanged })
                }
                let terminal = try XCTUnwrap(client.lastFoundationObservationForQualification)
                XCTAssertTrue(terminal.cleanupComplete); XCTAssertTrue(terminal.nativeBalanced)
                XCTAssertEqual(terminal.closedHandles, 2); XCTAssertFalse(terminal.wrote)
                try await a.checkUnchanged(); try await b.checkUnchanged()
            } catch {
                pending.cancel()
                try? await self.release(client, id: request.transport.operation.operationID)
                _ = try? await pending.value
                if let index = mutationIndex { try await T049PDF.restore(files[index]) }
                throw error
            }
        }
    }
    #endif

    // MARK: Current public transport only

    private func comparisonWire(_ left: T049Source, _ right: T049Source) throws -> Data {
        let files = left.binding == right.binding ? [left] : [left, right]
        let operation = OperationRequest(operationID: UUID(), sessionID: left.binding.sessionID,
            expectedRevisionID: left.binding.revisionID,
            command: .compare(left: left.binding, right: right.binding, alignment: .pageTextRenderHeuristic),
            idempotencyKey: UUID(), additionalSources: Array(files.dropFirst().map(\.binding)))
        let transport = WorkerTransportRequest(schemaVersion: 1, operation: operation,
            sources: files.map { $0.transportSource(operation.operationID) },
            // Inert v1-required correlation metadata; NO file/FD exists for it.
            stage: .init(stageID: UUID(), resourceIdentifier: Data(repeating: 0xA9, count: 16), byteLimit: 1))
        try WorkerTransportCodec.validate(transport)
        // Existing initializer is a raw carrier. .inspect is the encodable
        // placeholder, not a claim that inspect accepts a compare command.
        let seed = FoundationStageRequest(transport: transport, manifest: left.manifest, phase: .inspect)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(seed)) as? [String: Any])
        object["phase"] = "compare"
        object["comparisonManifests"] = try T049JSON.object(files.map(\.manifest))
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    private func decodeRequest(_ bytes: Data) throws -> FoundationStageRequest {
        // The first genuine expected RED is here: unknown comparisonManifests /
        // closed phase. Do not catch it as a successful worker refusal.
        try WorkerTransportCodec.decode(FoundationStageRequest.self, bytes)
    }
    private func request(_ left: T049Source, _ right: T049Source) throws -> FoundationStageRequest {
        let value = try decodeRequest(comparisonWire(left, right))
        try value.validate(); XCTAssertFalse(value.phase.requiresStage)
        XCTAssertNil(value.transport.operation.outputIntent); XCTAssertNil(value.transport.operation.consentReceipt)
        return value
    }
    private func compare(_ request: FoundationStageRequest, files: [T049Source], client: DocumentWorkerClient) async throws -> CompareResult {
        let reply = try await self.reply(request, files: files, client: client)
        return try result(reply, request: request, left: files[0], right: files.last!)
    }
    private func reply(_ request: FoundationStageRequest, files: [T049Source], client: DocumentWorkerClient,
                       credential: EphemeralPDFCredential? = nil) async throws -> FoundationStageReply {
        let reply = try await client.execute(request, credential: credential, sources: files.map(\.source), stages: [])
        try assertClean(reply, request: request, count: files.count, client: client)
        XCTAssertNil(reply.error)
        for file in files { try await file.checkUnchanged() }
        return reply
    }
    private func result(_ reply: FoundationStageReply, request: FoundationStageRequest,
                        left: T049Source, right: T049Source) throws -> CompareResult {
        let payload = try XCTUnwrap(T049JSON.optionalComparison(reply), "Successful comparison must carry comparison")
        let result = try PageOperationCodec.decode(CompareResult.self, from: payload)
        try result.validate(for: request.transport.operation)
        try result.validate(left: left.expectedSource, right: right.expectedSource)
        XCTAssertEqual(result.pages.compactMap(\.leftPageID), left.manifest.pageIDs)
        XCTAssertEqual(result.pages.compactMap(\.rightPageID), right.manifest.pageIDs)
        XCTAssertEqual(Set(result.limitations), Set(CompareLimitation.allCases))
        XCTAssertEqual(result.limitations.count, CompareLimitation.allCases.count)
        // validate() also checks finite positive bounds within EACH unrotated
        // crop box, absence on nil sides, and complete ordered occurrence use.
        try result.validate()
        return result
    }
    private func assertClean(_ reply: FoundationStageReply, request: FoundationStageRequest,
                             count: Int, client: DocumentWorkerClient) throws {
        try reply.validate(for: request)
        let cleanup = try XCTUnwrap(reply.cleanup)
        try cleanup.validate(for: request)
        XCTAssertEqual(cleanup.received, count); XCTAssertEqual(cleanup.closed, count)
        XCTAssertNil(reply.stage); XCTAssertTrue(client.foundationDrained)
        XCTAssertEqual(reply.operationID, request.transport.operation.operationID)
        XCTAssertEqual(reply.revision, request.transport.sources[0].revision)
        XCTAssertNil(reply.readerQuery); XCTAssertNil(reply.readerRender); XCTAssertNil(reply.textEditing)
        #if DEBUG
        let local = try client.qualificationSnapshot()
        XCTAssertEqual(local.ownedHandleCount, 0); XCTAssertEqual(local.activeConnectionCount, 0)
        XCTAssertEqual(local.duplicatedHandleCount, local.closedHandleCount)
        XCTAssertEqual(local.closeFailureCount, 0)
        #endif
    }
    private func refuses(_ code: OperationErrorCode, _ request: FoundationStageRequest, files: [T049Source],
                         client: DocumentWorkerClient, credential: EphemeralPDFCredential? = nil) async throws {
        // Request admission occurs at the call site OUTSIDE this function. Native
        // negatives require a real clean reply, not any thrown schema error.
        let reply = try await client.execute(request, credential: credential, sources: files.map(\.source), stages: [])
        try assertClean(reply, request: request, count: files.count, client: client)
        XCTAssertEqual(reply.error?.code, code); XCTAssertNil(reply.inspection)
        XCTAssertNil(try T049JSON.optionalComparison(reply))
        for file in files { try await file.checkUnchanged() }
    }
    private func assertRows(_ result: CompareResult, kinds: [CompareDifferenceKind], left: [PageID?], right: [PageID?]) {
        XCTAssertEqual(result.pages.map(\.kind), kinds)
        XCTAssertEqual(result.pages.map(\.leftPageID), left)
        XCTAssertEqual(result.pages.map(\.rightPageID), right)
    }
    private func renderOnly(_ a: T049Source, _ b: T049Source) async throws {
        let old = try await a.observation(1), new = try await b.observation(1)
        XCTAssertEqual(old.utf16, new.utf16); XCTAssertNotEqual(old.rasterHash, new.rasterHash)
        guard old.utf16 == new.utf16, old.rasterHash != new.rasterHash else {
            throw OperationError(code: .verificationFailed)
        }
        try await withClient { client in
            let result = try await self.compare(self.request(a, b), files: [a, b], client: client)
            self.assertRows(result, kinds: [.unchanged, .changed, .unchanged],
                left: a.manifest.pageIDs.map(Optional.some), right: b.manifest.pageIDs.map(Optional.some))
            XCTAssertFalse(result.pages[1].leftBounds.isEmpty); XCTAssertFalse(result.pages[1].rightBounds.isEmpty)
            XCTAssertTrue(result.limitations.contains(.appearanceSampling))
        }
    }
    private func owned(_ pages: [T049Page]) async throws -> T049Source {
        let bytes = try await T049PDF.onLane { T049PDF.bytes(pages) }
        return try await owned(bytes: bytes, pages: pages)
    }
    private func owned(bytes: Data, pages: [T049Page], qualify: Bool = true) async throws -> T049Source {
        let file = try await T049Source.make(bytes: bytes, pages: pages, qualify: qualify)
        addTeardownBlock { try await file.finish() }
        return file
    }
    private func withClient(_ body: @MainActor (DocumentWorkerClient) async throws -> Void) async throws {
        let client = DocumentWorkerClient()
        defer { client.close() }
        try await body(client)
    }
    #if DEBUG
    private func release(_ client: DocumentWorkerClient, id: UUID) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        repeat {
            do { _ = try await client.controlFoundationForQualification(id, action: "release"); return }
            catch let error as OperationError where error.code == .resourceLimit { }
            await Task.yield()
        } while ContinuousClock.now < deadline
        throw OperationError(code: .verificationFailed)
    }
    #endif
}

// MARK: Test-owned files and independent fixture observations

private nonisolated struct T049Page: Sendable {
    let text: String
    let vector: String?
    let image: String?
    let crop: PDFRect
    let rotation: Int
    let unicodeGlyph: Bool
    let savedAppearance: String?
    init(_ text: String, vector: String? = nil, image: String? = nil,
         crop: PDFRect = .init(x: 0, y: 0, width: 612, height: 792), rotation: Int = 0, unicodeGlyph: Bool = false,
         savedAppearance: String? = nil) {
        self.text = text; self.vector = vector; self.image = image; self.crop = crop
        self.rotation = rotation; self.unicodeGlyph = unicodeGlyph
        self.savedAppearance = savedAppearance
    }
    var geometry: PageGeometry {
        .init(mediaBox: .init(x: 0, y: 0, width: 612, height: 792), cropBox: crop, rotationDegrees: rotation)
    }
}

private nonisolated struct T049Source: Sendable {
    let root: URL
    let url: URL
    let bytes: Data
    let pages: [T049Page]
    let source: FileHandle
    let prepared: FileAccessPreparedSource
    let binding: OperationSourceBinding
    let manifest: PageManifest
    var identity: SourceIdentity { prepared.sourceIdentity }
    func id(_ index: Int) -> PageID { manifest.pageIDs[index] }
    var expectedSource: CompareSource {
        .init(binding: binding, identity: identity, pages: zip(manifest.pageIDs, pages).map { .init(pageID: $0.0, geometry: $0.1.geometry) })
    }
    func transportSource(_ id: UUID) -> WorkerSourceDescriptor {
        .init(operationID: id, sessionID: binding.sessionID,
            revision: .init(revisionID: binding.revisionID, contentHash: identity.contentHash),
            identity: identity, byteCount: prepared.fingerprint.byteCount)
    }
    static func make(bytes: Data, pages: [T049Page], qualify: Bool) async throws -> Self {
        let root = try await T049PDF.onLane {
            // Foundation may reintroduce /var; use the existing POSIX-physical
            // test root without weakening production O_NOFOLLOW_ANY admission.
            let parent = try physicalTestTemporaryDirectory()
            let root = parent.appendingPathComponent("T049-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            do {
                try bytes.write(to: root.appendingPathComponent("source.pdf"), options: .withoutOverwriting)
                if qualify { try T049PDF.qualify(bytes, pages: pages) }
                return root
            } catch { try? FileManager.default.removeItem(at: root); throw error }
        }
        let url = root.appendingPathComponent("source.pdf")
        do {
            let access = FileGrantStore()
            let prepared = try await access.prepareReadDescriptor(
                for: .init(id: UUID(), selectedURL: url, role: .sourceRead), operationID: UUID())
            do {
                // Never escape the borrowed FD. Only this NEW F_DUPFD_CLOEXEC
                // close obligation is handed to FileHandle and later the client.
                let source = try await prepared.descriptor.withUnsafeFileDescriptor { fd in
                    let copy = fcntl(fd, F_DUPFD_CLOEXEC, 0)
                    guard copy >= 0 else { throw OperationError(code: .accessRevoked) }
                    return FileHandle(fileDescriptor: copy, closeOnDealloc: false)
                }
                let result = Self(root: root, url: url, bytes: bytes, pages: pages, source: source, prepared: prepared,
                    binding: .init(sessionID: .init(rawValue: UUID()), revisionID: .init(rawValue: UUID())),
                    manifest: .init(pageIDs: pages.map { _ in .init(rawValue: UUID()) }))
                do { try await result.checkUnchanged(); return result }
                catch { try? source.close(); throw error }
            } catch { try? await prepared.descriptor.close(); throw error }
        } catch { try? await T049PDF.onLane { try FileManager.default.removeItem(at: root) }; throw error }
    }
    func checkUnchanged() async throws {
        let bytes = self.bytes, expected = prepared.fingerprint, identity = self.identity, source = self.source
        try await prepared.descriptor.withUnsafeFileDescriptor { fd in
            for descriptor in [fd, source.fileDescriptor] {
                var info = stat()
                guard fstat(descriptor, &info) == 0, info.st_size == Int64(bytes.count), info.st_nlink == 1,
                      fcntl(descriptor, F_GETFL) & O_ACCMODE == O_RDONLY,
                      UInt64(UInt32(bitPattern: info.st_dev)) == expected.identity.volumeID,
                      UInt64(info.st_ino) == expected.identity.fileID else { throw OperationError(code: .sourceChanged) }
                var readback = Data(count: bytes.count)
                let count = readback.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress, $0.count, 0) }
                guard count == bytes.count, readback == bytes, T049PDF.hash(readback) == identity.contentHash,
                      expected.byteCount == Int64(bytes.count), expected.sha256 == identity.contentHash else {
                    throw OperationError(code: .sourceChanged)
                }
            }
        }
        try await T049PDF.onLane {
            guard try Data(contentsOf: url) == bytes,
                  try FileManager.default.contentsOfDirectory(atPath: root.path) == ["source.pdf"] else {
                throw OperationError(code: .verificationFailed)
            }
        }
    }
    func observation(_ index: Int) async throws -> T049PDF.Observation {
        try await T049PDF.onLane { try T049PDF.observe(bytes, index: index) }
    }
    func finish() async throws {
        var failure: (any Error)?
        do { try await checkUnchanged() } catch { failure = error }
        do { try await T049PDF.onLane { try source.close() } } catch { failure = error }
        do { try await prepared.descriptor.close() } catch { failure = error }
        do { try await T049PDF.onLane { try FileManager.default.removeItem(at: root) } } catch { failure = error }
        if let failure { throw failure }
    }
}

private nonisolated enum T049PDF {
    static func restore(_ source: T049Source) async throws {
        try await onLane {
            let handle = try FileHandle(forWritingTo: source.url)
            defer { try? handle.close() }
            try handle.write(contentsOf: source.bytes)
            try handle.truncate(atOffset: UInt64(source.bytes.count))
            try handle.synchronize()
        }
    }
    struct Observation: Sendable { let utf16: [UInt16]; let rasterHash: String }
    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    static func onLane<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached { try autoreleasepool(invoking: body) }.value
    }
    static func qualify(_ bytes: Data, pages: [T049Page]) throws {
        let document = try XCTUnwrap(PDFDocument(data: bytes))
        XCTAssertFalse(document.isLocked); XCTAssertEqual(document.pageCount, pages.count)
        guard !document.isLocked, document.pageCount == pages.count else { throw OperationError(code: .verificationFailed) }
        for (index, expected) in pages.enumerated() {
            let page = try XCTUnwrap(document.page(at: index))
            let text = (page.string ?? "").trimmingCharacters(in: .newlines)
            XCTAssertEqual(Array(text.utf16), Array(expected.text.utf16), "Fixture exact UTF16, page \(index)")
            let crop = page.bounds(for: .cropBox), media = page.bounds(for: .mediaBox)
            XCTAssertEqual(crop, CGRect(x: expected.crop.x, y: expected.crop.y, width: expected.crop.width, height: expected.crop.height))
            XCTAssertEqual(media, CGRect(x: 0, y: 0, width: 612, height: 792)); XCTAssertEqual(page.rotation, expected.rotation)
            guard Array(text.utf16) == Array(expected.text.utf16),
                  crop == CGRect(x: expected.crop.x, y: expected.crop.y, width: expected.crop.width, height: expected.crop.height),
                  media == CGRect(x: 0, y: 0, width: 612, height: 792), page.rotation == expected.rotation else {
                throw OperationError(code: .verificationFailed)
            }
        }
    }
    static func observe(_ bytes: Data, index: Int) throws -> Observation {
        let document = try XCTUnwrap(PDFDocument(data: bytes)), page = try XCTUnwrap(document.page(at: index))
        let utf16 = Array((page.string ?? "").trimmingCharacters(in: .newlines).utf16)
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        let pdf = try XCTUnwrap(CGPDFDocument(provider)), cgPage = try XCTUnwrap(pdf.page(at: index + 1))
        let width = 306, height = 396
        var pixels = Data(count: width * height * 4)
        try pixels.withUnsafeMutableBytes { raw in
            let context = try XCTUnwrap(CGContext(data: raw.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            let rect = CGRect(x: 0, y: 0, width: width, height: height)
            context.setFillColor(gray: 1, alpha: 1); context.fill(rect)
            context.concatenate(cgPage.getDrawingTransform(.cropBox, rect: rect, rotate: 0, preserveAspectRatio: true))
            context.drawPDFPage(cgPage)
        }
        return Observation(utf16: utf16, rasterHash: hash(pixels))
    }
    /// Independently authored classic-xref bytes. No production comparison,
    /// page-operation writer, SDK serializer or fixture under test produces them.
    static func bytes(_ pages: [T049Page]) -> Data {
        var objects = ["<< /Type /Catalog /Pages 2 0 R >>", "", "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"]
        var kids: [Int] = []
        for page in pages {
            var font = 3
            if page.unicodeGlyph {
                let mapping = page.text.utf16.map { String(format: "%04X", $0) }.joined()
                let cmap = "/CIDInit /ProcSet findresource begin\n12 dict begin\nbegincmap\n/CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def\n/CMapName /T049 def\n/CMapType 2 def\n1 begincodespacerange\n<00> <FF>\nendcodespacerange\n1 beginbfchar\n<80> <\(mapping)>\nendbfchar\nendcmap\nCMapName currentdict /CMap defineresource pop\nend\nend\n"
                objects.append(stream(cmap)); let cmapID = objects.count
                objects.append("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding << /Type /Encoding /Differences [128 /eacute] >> /ToUnicode \(cmapID) 0 R >>")
                font = objects.count
            }
            var imageResource = "", draw = ""
            if let color = page.vector { draw += "q \(color) rg 120 220 180 120 re f Q\n" }
            if let pixel = page.image {
                let hex = String(repeating: pixel, count: 4) + ">\n"
                objects.append("<< /Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /ASCIIHexDecode /Length \(hex.utf8.count) >>\nstream\n\(hex)endstream")
                imageResource = "/XObject << /Im1 \(objects.count) 0 R >>"
                draw += "q 180 0 0 120 120 220 cm /Im1 Do Q\n"
            }
            let literal = page.text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "(", with: "\\(").replacingOccurrences(of: ")", with: "\\)")
            let operand = page.unicodeGlyph ? "<80>" : "(\(literal))"
            objects.append(stream("BT /F1 18 Tf 72 650 Td \(operand) Tj ET\n" + draw)); let content = objects.count
            var annotations = ""
            if let color = page.savedAppearance {
                let paint = "q \(color) rg 0 0 180 120 re f Q\n"
                objects.append("<< /Type /XObject /Subtype /Form /BBox [0 0 180 120] /Resources << >> /Length \(paint.utf8.count) >>\nstream\n\(paint)endstream")
                let appearance = objects.count
                // Identical fallback properties; only actual saved AP changes.
                objects.append("<< /Type /Annot /Subtype /Square /Rect [120 220 300 340] /F 4 /C [0 1 0] /AP << /N \(appearance) 0 R >> >>")
                annotations = "/Annots [\(objects.count) 0 R]"
            }
            let c = page.crop
            objects.append("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /CropBox [\(c.x) \(c.y) \(c.x + c.width) \(c.y + c.height)] /Rotate \(page.rotation) /Resources << /Font << /F1 \(font) 0 R >> \(imageResource) >> /Contents \(content) 0 R \(annotations) >>")
            kids.append(objects.count)
        }
        objects[1] = "<< /Type /Pages /Kids [\(kids.map { "\($0) 0 R" }.joined(separator: " "))] /Count \(kids.count) >>"
        return serialize(objects)
    }
    static func textBudgetBytes(rows: Int = 1_000, pageCount: Int = 1) -> Data {
        // 1,001,000 literal ASCII glyphs. 0.5pt Helvetica fits 1,001 As
        // within the page width; 1,000 rows with 0.6pt leading fit vertically.
        let line = "(" + String(repeating: "A", count: 1_001) + ") Tj T*\n"
        let content = "BT /F1 0.5 Tf 0.6 TL 72 750 Td\n" + String(repeating: line, count: rows) + "ET\n"
        var objects = ["<< /Type /Catalog /Pages 2 0 R >>", "", "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"]
        var kids: [Int] = []
        for _ in 0..<pageCount {
            objects.append(stream(content)); let contentID = objects.count
            objects.append("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 3 0 R >> >> /Contents \(contentID) 0 R >>")
            kids.append(objects.count)
        }
        objects[1] = "<< /Type /Pages /Kids [\(kids.map { "\($0) 0 R" }.joined(separator: " "))] /Count \(pageCount) >>"
        return serialize(objects)
    }
    private static func serialize(_ objects: [String]) -> Data {
        var bytes = Data("%PDF-1.7\n".utf8), offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(bytes.count); bytes.append(Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8))
        }
        let xref = bytes.count
        bytes.append(Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8))
        for offset in offsets { bytes.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        bytes.append(Data("trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return bytes
    }
    private static func stream(_ content: String) -> String {
        "<< /Length \(content.utf8.count) >>\nstream\n\(content)endstream"
    }
    struct Protected: Sendable { let bytes: Data; let user: EphemeralPDFCredential; let owner: EphemeralPDFCredential }
    static func protected(_ bytes: Data, allowCopy: Bool) async throws -> Protected {
        try await onLane {
            let document = try XCTUnwrap(PDFDocument(data: bytes))
            let user = UUID().uuidString, owner = UUID().uuidString
            let access: UInt = allowCopy ? PDFAccessPermissions.allowsContentCopying.rawValue : PDFAccessPermissions.allowsDocumentChanges.rawValue
            let output = try XCTUnwrap(document.dataRepresentation(options: [
                PDFDocumentWriteOption.ownerPasswordOption.rawValue: owner,
                PDFDocumentWriteOption.userPasswordOption.rawValue: user,
                PDFDocumentWriteOption.accessPermissionsOption.rawValue: NSNumber(value: access)]))
            for (password, role) in [(user, PDFDocumentPermissions.user), (owner, .owner)] {
                let fresh = try XCTUnwrap(PDFDocument(data: output))
                let encrypted = fresh.isEncrypted, locked = fresh.isLocked
                XCTAssertTrue(encrypted); XCTAssertTrue(locked)
                let unlocked = fresh.unlock(withPassword: password)
                XCTAssertTrue(unlocked); XCTAssertEqual(fresh.permissionsStatus, role)
                XCTAssertEqual(fresh.pageCount, document.pageCount)
                if role == .user { XCTAssertEqual(fresh.allowsCopying, allowCopy) }
                guard encrypted, locked, unlocked, !fresh.isLocked, fresh.permissionsStatus == role,
                      fresh.pageCount == document.pageCount,
                      role != .user || fresh.allowsCopying == allowCopy else { throw OperationError(code: .verificationFailed) }
                for index in 0..<document.pageCount {
                    let before = try XCTUnwrap(document.page(at: index)), after = try XCTUnwrap(fresh.page(at: index))
                    guard Array((before.string ?? "").utf16) == Array((after.string ?? "").utf16),
                          before.bounds(for: .mediaBox) == after.bounds(for: .mediaBox),
                          before.bounds(for: .cropBox) == after.bounds(for: .cropBox), before.rotation == after.rotation else {
                        throw OperationError(code: .verificationFailed)
                    }
                }
            }
            return Protected(bytes: output, user: try .init(password: user), owner: try .init(password: owner))
        }
    }
}

/// Test-local JSON bookkeeping only; no alternate production protocol/decoder.
private nonisolated enum T049JSON {
    static func object<T: Encodable>(_ value: T) throws -> Any { try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) }
    static func value(_ bytes: Data, path: [String]) throws -> Any {
        var node = try JSONSerialization.jsonObject(with: bytes)
        for key in path {
            if let array = node as? [Any], let index = Int(key), array.indices.contains(index) { node = array[index] }
            else { node = try XCTUnwrap((node as? [String: Any])?[key]) }
        }
        return node
    }
    static func replacing(_ bytes: Data, path: [String], value: Any) throws -> Data {
        func edit(_ node: Any, _ path: ArraySlice<String>) throws -> Any {
            guard let key = path.first else { return value }
            if var array = node as? [Any], let index = Int(key), array.indices.contains(index) {
                array[index] = try edit(array[index], path.dropFirst()); return array
            }
            var dictionary = try XCTUnwrap(node as? [String: Any])
            dictionary[key] = try edit(dictionary[key] ?? [:], path.dropFirst()); return dictionary
        }
        return try JSONSerialization.data(withJSONObject: edit(JSONSerialization.jsonObject(with: bytes), path[...]), options: [.sortedKeys])
    }
    static func removing(_ bytes: Data, key: String) throws -> Data {
        var dictionary = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        dictionary.removeValue(forKey: key)
        return try JSONSerialization.data(withJSONObject: dictionary)
    }
    static func optionalComparison(_ reply: FoundationStageReply) throws -> Data? {
        let dictionary = try XCTUnwrap(object(reply) as? [String: Any])
        guard let payload = dictionary["comparison"] else { return nil }
        // Null is not absence, and must not satisfy a refusal assertion.
        guard !(payload is NSNull) else { throw OperationError(code: .unsupportedContent) }
        return try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }
}
