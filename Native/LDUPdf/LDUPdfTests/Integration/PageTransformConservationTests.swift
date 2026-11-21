import CoreGraphics
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// Source-prepared only. Parent owns native compilation, execution and review.
/// The old 19 RPC / 10 calibration method bodies and raw captures are unchanged.
@MainActor final class PageTransformConservationTests: XCTestCase {
    #if DEBUG && T035_TEST_HOST
    nonisolated func testConservingTenActualRecipesPassStrictVerifierAndLiteralSavedReadback() throws {
        try NativeExecutionLane.queue.sync {
            for recipe in T048RawTransform.recipes {
                let outputs = try LDUPdfNativeStage.transformPagesConserving(try recipe.inspectedInputs(),
                    plans: recipe.plans(), safePoint: { true })
                XCTAssertEqual(outputs.count, recipe.groups.count)
                let request = try T048Wire.admit(recipe.command)
                for (index, bytes) in outputs.enumerated() {
                    try PageTransformVerifier.verify(candidate: bytes, sourceBytes: recipe.bytes, request: request, outputIndex: index)
                    try recipe.assertLiteralOutput(bytes, outputIndex: index)
                    try Self.assertRender(bytes, literal: recipe.groups[index].map(\.expected))
                }
            }
        }
    }

    nonisolated func testActualRawProofRejectsCountOrderContentsGeometryResourceAndAliasMutants() throws {
        try NativeExecutionLane.queue.sync {
            let recipe = try XCTUnwrap(T048RawTransform.recipes.first)
            let inputs = try recipe.inspectedInputs(), plans = recipe.plans()
            let raw = try LDUPdfNativeStage.transformPages(inputs, plans: plans, safePoint: { true })
            try Self.prove(inputs, plans, raw) // Genuine raw positive BEFORE mutations.
            let original = try T048ConservationPDF(XCTUnwrap(raw.first)), pages = try original.pages
            var count = original; try count.setPages(Array(pages.dropLast()))
            var order = original; var swapped = pages; swapped.swapAt(0, 1); try order.setPages(swapped)
            var contents = original
            let wrongStream = try contents.reference("Contents", object: pages[1])
            try contents.replace("/Contents\\s*\\d+\\s+0\\s+R", object: pages[0], with: "/Contents \(wrongStream) 0 R")
            var geometry = original; try geometry.replace("/Rotate\\s*-?\\d+", object: pages[0], with: "/Rotate 90")
            var resource = original
            let font = try resource.reference("F1", object: pages[0])
            try resource.replace("/BaseFont\\s*/Helvetica", object: font, with: "/BaseFont /Courier")
            var alias = original; try alias.cloneFont(on: pages[1])
            for (label, mutant) in [("count", count), ("order", order), ("contents", contents),
                                     ("geometry", geometry), ("resource", resource), ("alias", alias)] {
                XCTAssertThrowsError(try Self.prove(inputs, plans, [mutant.pdf()]), label) {
                    XCTAssertEqual(($0 as NSError).domain, "LDUPdfPageConservationProof", label)
                    XCTAssertEqual(($0 as NSError).code, 9, label)
                }
            }
        }
    }

    nonisolated func testActualRawProofBindsWrongSourceWrongIntentAndOutputTampering() throws {
        try NativeExecutionLane.queue.sync {
            let recipe = try XCTUnwrap(T048RawTransform.recipes.first)
            let inputs = try recipe.inspectedInputs(), plans = recipe.plans()
            let raw = try LDUPdfNativeStage.transformPages(inputs, plans: plans, safePoint: { true })
            try Self.prove(inputs, plans, raw)
            var changed = T048SyntheticPDF.a
            changed[2] = .init(label: "T048 changed source", media: changed[2].media, crop: changed[2].crop,
                rotation: changed[2].rotation, markerWidth: 33)
            let wrong = LDUPdfPageInput(bytes: T048SyntheticPDF.pdf(changed), pageCount: 4,
                authoredPermissions: inputs[0].authoredPermissions, requiredPermissions: inputs[0].requiredPermissions)
            XCTAssertThrowsError(try Self.prove([wrong], plans, raw)) { XCTAssertEqual(($0 as NSError).code, 9) }
            let wrongOrder = LDUPdfPagePlan(pages: [plans[0].pages[1], plans[0].pages[0], plans[0].pages[2], plans[0].pages[3]], retainPrimaryOrder: false)
            XCTAssertThrowsError(try Self.prove(inputs, [wrongOrder], raw)) { XCTAssertEqual(($0 as NSError).code, 9) }
            let other = try XCTUnwrap(T048RawTransform.recipes.first { $0.name == "rotate" })
            let stale = try LDUPdfNativeStage.transformPages(try other.inspectedInputs(), plans: other.plans(), safePoint: { true })
            XCTAssertThrowsError(try Self.prove(inputs, plans, stale)) { XCTAssertEqual(($0 as NSError).code, 9) }
            var tampered = try XCTUnwrap(raw.first)
            // Physical stream corruption, not an early descriptor/hash negative.
            let marker = try XCTUnwrap(tampered.range(of: Data("stream\r\n".utf8)))
            tampered[marker.upperBound + 3] ^= 0x40
            XCTAssertThrowsError(try Self.prove(inputs, plans, [tampered])) { XCTAssertEqual(($0 as NSError).code, 9) }
        }
    }

    nonisolated func testActualRawProofRejectsMergingEqualButDistinctSourceFontObjects() throws {
        try NativeExecutionLane.queue.sync {
            var source = try T048ConservationPDF(T048SyntheticPDF.pdf(T048SyntheticPDF.a))
            try source.cloneFont(on: source.pages[1])
            let input = try Self.input(source.pdf(), required: 8)
            let plans = try XCTUnwrap(T048RawTransform.recipes.first).plans()
            let raw = try LDUPdfNativeStage.transformPages([input], plans: plans, safePoint: { true })
            try Self.prove([input], plans, raw)
            var merged = try T048ConservationPDF(XCTUnwrap(raw.first)), pages = try merged.pages
            let shared = try merged.reference("F1", object: pages[0])
            let distinct = try merged.reference("F1", object: pages[3])
            XCTAssertNotEqual(shared, distinct)
            try merged.replace("/F1\\s*\\d+\\s+0\\s+R", object: pages[3], with: "/F1 \(shared) 0 R")
            XCTAssertThrowsError(try Self.prove([input], plans, [merged.pdf()])) { XCTAssertEqual(($0 as NSError).code, 9) }
        }
    }

    nonisolated func testSecondSplitRawCandidateMustPassBeforeAnyConservation() throws {
        try NativeExecutionLane.queue.sync {
            let recipe = try XCTUnwrap(T048RawTransform.recipes.first { $0.name == "split" })
            let inputs = try recipe.inspectedInputs(), plans = recipe.plans()
            var raw = try LDUPdfNativeStage.transformPages(inputs, plans: plans, safePoint: { true })
            XCTAssertEqual(raw.count, 2); try Self.prove(inputs, plans, raw)
            var second = try T048ConservationPDF(raw[1]), pages = try second.pages
            let wrong = try second.reference("Contents", object: pages[1])
            try second.replace("/Contents\\s*\\d+\\s+0\\s+R", object: pages[0], with: "/Contents \(wrong) 0 R")
            raw[1] = try second.pdf()
            XCTAssertThrowsError(try Self.prove(inputs, plans, raw)) { XCTAssertEqual(($0 as NSError).code, 9) }
        }
    }

    nonisolated func testFinalStrictVerifierStillRejectsIDEncodedStreamUnusedResourceAndAliasLoss() throws {
        try NativeExecutionLane.queue.sync {
            // F1 is deliberately unused by this literal paint-only source.
            let pages = T048SyntheticPDF.a, source = T048VerifierPDF.pdf(pages)
            let request = try Self.request(T048Wire.reorder, bytes: [source])
            let recipe = try XCTUnwrap(T048RawTransform.recipes.first), plans = recipe.plans()
            let input = try Self.input(source, required: 8)
            let raw = try LDUPdfNativeStage.transformPages([input], plans: plans, safePoint: { true })
            try Self.prove([input], plans, raw)
            let output = try XCTUnwrap(LDUPdfNativeStage.transformPagesConserving([input], plans: plans, safePoint: { true }).first)
            try PageTransformVerifier.verify(candidate: output, sourceBytes: [source], request: request, outputIndex: 0)
            let original = try T048ConservationPDF(output), ids = try original.pages
            var idLoss = original; try idLoss.addIDs()
            var encoded = original
            let rawGraph = try T048ConservationPDF(XCTUnwrap(raw.first)), rawPage = try XCTUnwrap(rawGraph.pages.first)
            let encodedStream = try rawGraph.reference("Contents", object: rawPage)
            let destinationStream = try encoded.reference("Contents", object: ids[0])
            encoded.objects[destinationStream] = try XCTUnwrap(rawGraph.objects[encodedStream])
            var unused = original
            let font = try unused.reference("F1", object: ids[2])
            try unused.replace("/BaseFont\\s*/Helvetica", object: font, with: "/BaseFont /Courier")
            var alias = original; try alias.cloneFont(on: ids[2])
            for mutant in [idLoss, encoded, unused, alias] {
                XCTAssertThrowsError(try PageTransformVerifier.verify(candidate: mutant.pdf(), sourceBytes: [source],
                    request: request, outputIndex: 0)) { XCTAssertEqual(($0 as? OperationError)?.code, .fidelityRequiresReview) }
            }
        }
    }

    nonisolated func testOriginalInfoPrivateValuesAndBothIDsSurviveActualConservation() throws {
        try NativeExecutionLane.queue.sync {
            let info = "<< /Title (T048 original) /Private << /Token (retained) /Number 0.010 >> >>"
            let source = T048VerifierPDF.pdf(T048SyntheticPDF.a, info: info, ids: "[<00112233><44556677>]")
            let recipe = try XCTUnwrap(T048RawTransform.recipes.first), input = try Self.input(source, required: 8)
            let raw = try LDUPdfNativeStage.transformPages([input], plans: recipe.plans(), safePoint: { true })
            try Self.captureDiagnostic("private-info", inputs: [source], raw: raw)
            let output = try XCTUnwrap(LDUPdfNativeStage.transformPagesConserving([input], plans: recipe.plans(), safePoint: { true }).first)
            let request = try Self.request(T048Wire.reorder, bytes: [source])
            try PageTransformVerifier.verify(candidate: output, sourceBytes: [source], request: request, outputIndex: 0)
            // Strict positive binds private Info plus BOTH original ID strings.
            let graph = try T048ConservationPDF(output)
            XCTAssertTrue(graph.trailer.contains("/ID")); XCTAssertTrue(graph.trailer.contains("/Info"))
        }
    }

    nonisolated func testRetainedAndCopiedSourceZeroAliasesSurviveNoncontiguousRuns() throws {
        try NativeExecutionLane.queue.sync {
            let f = T048SyntheticPDF.self
            let a = try Self.input(f.pdf(f.a), required: 24), b = try Self.input(f.pdf(f.b), required: 16)
            func occurrence(_ source: Int, _ ordinal: Int, retained: Bool) -> LDUPdfPageOccurrence {
                let page = source == 0 ? f.a[ordinal] : f.b[ordinal]
                return LDUPdfPageOccurrence(source: source, ordinal: ordinal, media: Self.rect(page.media), crop: Self.rect(page.crop),
                    rotation: page.rotation, change: .unchanged, retained: retained)
            }
            // A2 is both retained and explicitly copied. B2 and A2 copies recur
            // on each side of another source run, sharing their original fonts.
            let command = PageCommand.insert(sources: [T048Wire.a([1]), T048Wire.b([1]), T048Wire.a([1]), T048Wire.b([1])], at: 1)
            let plan = LDUPdfPagePlan(pages: [occurrence(0, 0, retained: true), occurrence(0, 1, retained: false),
                occurrence(1, 1, retained: false), occurrence(0, 1, retained: false), occurrence(1, 1, retained: false),
                occurrence(0, 1, retained: true), occurrence(0, 2, retained: true), occurrence(0, 3, retained: true)], retainPrimaryOrder: true)
            let raw = try LDUPdfNativeStage.transformPages([a, b], plans: [plan], safePoint: { true })
            try Self.captureDiagnostic("interleaved-alias", inputs: [a.bytes, b.bytes], raw: raw)
            try Self.prove([a, b], [plan], raw) // Alias loss here MUST block, never restore it.
            let output = try XCTUnwrap(LDUPdfNativeStage.transformPagesConserving([a, b], plans: [plan], safePoint: { true }).first)
            try PageTransformVerifier.verify(candidate: output, sourceBytes: [a.bytes, b.bytes],
                request: Self.request(command, bytes: [a.bytes, b.bytes]), outputIndex: 0)
            try Self.assertRender(output, literal: [f.a1, f.a2, f.b2, f.a2, f.b2, f.a2, f.a3, f.a4])
        }
    }

    func testServiceRejectsChangedBytesAndStaleRevisionBeforeConservation() async throws {
        _ = try T048Wire.admit(T048Wire.reorder)
        let files = try await Task.detached {
            try T048Files.make(a: T048SyntheticPDF.pdf(T048SyntheticPDF.a), usesB: false)
        }.value
        let client = DocumentWorkerClient()
        addTeardownBlock { @MainActor in
            client.close()
            try await Task.detached { try files.finish(changed: true) }.value
        }
        let request = try T048Wire.decode(T048Wire.proposal(T048Wire.reorder,
            descriptors: files.descriptors, stage: files.stageDescriptor))
        try await Task.detached { try files.changeA() }.value
        do {
            let reply = try await client.execute(request, credential: nil, sources: files.sources, stages: [files.stage])
            try reply.validate(for: request)
            XCTAssertEqual(reply.error?.code, .sourceChanged)
            XCTAssertNil(reply.stage)
            XCTAssertNil(reply.pageTransform)
        } catch { XCTAssertEqual((error as? OperationError)?.code, .sourceChanged) }
        XCTAssertTrue(client.foundationDrained)
        let empty = try await Task.detached { try files.stageBytes().isEmpty }.value
        XCTAssertTrue(empty)
        var proposal = try T048Wire.proposal(T048Wire.reorder)
        var transform = try XCTUnwrap(proposal["pageTransform"] as? [String: Any])
        var sources = try XCTUnwrap(transform["sources"] as? [[String: Any]])
        var binding = try XCTUnwrap(sources[0]["binding"] as? [String: Any])
        binding["revisionID"] = try T048Wire.object(RevisionID(rawValue: UUID()))
        sources[0]["binding"] = binding; transform["sources"] = sources; proposal["pageTransform"] = transform
        XCTAssertThrowsError(try T048Wire.decode(proposal)) { XCTAssertEqual(($0 as? OperationError)?.code, .revisionConflict) }
    }

    nonisolated func testIntermediateAndProductionCancellationDoNotReturnSuccessBytes() throws {
        try NativeExecutionLane.queue.sync {
            let recipe = try XCTUnwrap(T048RawTransform.recipes.first), inputs = try recipe.inspectedInputs(), plans = recipe.plans()
            let raw = try LDUPdfNativeStage.transformPages(inputs, plans: plans, safePoint: { true })
            try Self.prove(inputs, plans, raw)
            var calls = 0
            XCTAssertThrowsError(try LDUPdfPageConservationQualification.verify(inputs, plans: plans, candidates: raw, safePoint: {
                calls += 1; return calls < 16
            })) { XCTAssertEqual(($0 as NSError).code, 3) }
            XCTAssertEqual(calls, 16)
            XCTAssertThrowsError(try LDUPdfNativeStage.transformPagesConserving(inputs, plans: plans, safePoint: { false })) {
                XCTAssertEqual(($0 as NSError).code, 3)
            }
            XCTAssertEqual((try LDUPdfNativeStage.inspect(inputs[0].bytes, password: nil)["pageCount"] as? NSNumber)?.intValue, 4)
        }
    }

    nonisolated func testConservationCancellationAfterGenuineRawOperationClosesBeforeNextInspection() throws {
        try NativeExecutionLane.queue.sync {
            let recipe = try XCTUnwrap(T048RawTransform.recipes.first), inputs = try recipe.inspectedInputs(), plans = recipe.plans()
            var rawPoints = 0
            _ = try LDUPdfNativeStage.transformPages(inputs, plans: plans, safePoint: { rawPoints += 1; return true })
            var totalPoints = 0
            let positive = try LDUPdfNativeStage.transformPagesConserving(inputs, plans: plans, safePoint: { totalPoints += 1; return true })
            XCTAssertEqual(positive.count, 1); XCTAssertGreaterThan(totalPoints, rawPoints + 8)
            // Same deterministic prefix through the actual raw operation; this
            // threshold is beyond it and inside conservation, not pre-dispatch.
            let threshold = rawPoints + 5
            var points = 0
            XCTAssertThrowsError(try LDUPdfNativeStage.transformPagesConserving(inputs, plans: plans, safePoint: {
                points += 1; return points < threshold
            })) { XCTAssertEqual(($0 as NSError).code, 3) }
            XCTAssertEqual(points, threshold)
            XCTAssertEqual((try LDUPdfNativeStage.inspect(inputs[0].bytes, password: nil)["pageCount"] as? NSNumber)?.intValue, 4)
        }
    }

    nonisolated func testActualRawInfoDecimalSameValueRejectsUnequalTypeStringAndStructureChanges() throws {
        try NativeExecutionLane.queue.sync {
            let (input, plans, raw) = try Self.decimalRaw()
            // Genuine public MovePages serialization, not a fabricated positive.
            try Self.prove([input], plans, [raw])
            let original = try T048ConservationPDF(raw)
            XCTAssertEqual(try T048ConservationPDF(input.bytes).infoNumber, "0.010")
            XCTAssertEqual(try original.infoNumber, ".01")
            var same = original; try same.setInfoNumber("0.010")
            try Self.prove([input], plans, [same.pdf()])
            for token in [".011", "-.01", "0", "(.01)", "/Decimal", "[.01]", "<< /Value .01 >>"] {
                var mutant = original; try mutant.setInfoNumber(token)
                XCTAssertThrowsError(try Self.prove([input], plans, [mutant.pdf()]), token) {
                    XCTAssertEqual(($0 as NSError).code, 9)
                }
            }
            var string = original; try string.replace("/Token\\s*\\(retained\\)", object: string.info, with: "/Token (changed)")
            var key = original; try key.appendDictionaryEntry("/Unexpected .01", object: key.info)
            var missing = original; try missing.replace("/Token\\s*\\(retained\\)", object: missing.info, with: "")
            for mutant in [string, key, missing] {
                XCTAssertThrowsError(try Self.prove([input], plans, [mutant.pdf()])) { XCTAssertEqual(($0 as NSError).code, 9) }
            }
        }
    }

    nonisolated func testIntermediateInfoDecimalsRejectMalformedAndUnboundedTokens() throws {
        try NativeExecutionLane.queue.sync {
            let (input, plans, raw) = try Self.decimalRaw()
            try Self.prove([input], plans, [raw])
            for token in [".", "+", "--.01", ".0.1", ".01e0", "NaN"] {
                var mutant = try T048ConservationPDF(raw); try mutant.setInfoNumber(token)
                XCTAssertThrowsError(try Self.prove([input], plans, [mutant.pdf()]), token)
            }
            // Identical oversize values must refuse too: equality cannot bypass
            // the bound, even when both sides contain the same real token.
            let huge = "." + String(repeating: "1", count: 128)
            var source = try T048ConservationPDF(input.bytes), candidate = try T048ConservationPDF(raw)
            try source.setInfoNumber(huge); try candidate.setInfoNumber(huge)
            let boundedInput = Self.rebinding(input, bytes: try source.pdf())
            XCTAssertThrowsError(try Self.prove([boundedInput], plans, [candidate.pdf()])) { XCTAssertEqual(($0 as NSError).code, 2) }
        }
    }

    nonisolated func testIntermediateInfoDecimalsUseExactDigitsScaleAndSignBeyondBinaryPrecision() throws {
        try NativeExecutionLane.queue.sync {
            let (input, plans, raw) = try Self.decimalRaw()
            try Self.prove([input], plans, [raw])
            // Calibrations derived from the genuine raw graph. They exercise
            // the readonly proof, not PDFium's supported serialization range.
            for (old, same, unequal) in [("-0.010", "-.01", ".01"), ("-0.000", "+.0", ".001"),
                ("9007199254740993.010", "+09007199254740993.01", "9007199254740992.01"),
                ("0.0000000000000000000000000000001", ".00000000000000000000000000000010", ".00000000000000000000000000000011")] {
                var source = try T048ConservationPDF(input.bytes), candidate = try T048ConservationPDF(raw)
                try source.setInfoNumber(old); try candidate.setInfoNumber(same)
                let control = Self.rebinding(input, bytes: try source.pdf())
                try Self.prove([control], plans, [candidate.pdf()])
                try candidate.setInfoNumber(unequal)
                XCTAssertThrowsError(try Self.prove([control], plans, [candidate.pdf()])) { XCTAssertEqual(($0 as NSError).code, 9) }
            }
            var real = try T048ConservationPDF(input.bytes), integer = try T048ConservationPDF(raw)
            try real.setInfoNumber("0.0"); try integer.setInfoNumber("0")
            let typeControl = Self.rebinding(input, bytes: try real.pdf())
            // Equal decimal value still cannot change PDF real to integer.
            XCTAssertThrowsError(try Self.prove([typeControl], plans, [integer.pdf()])) { XCTAssertEqual(($0 as NSError).code, 9) }
        }
    }

    nonisolated func testIntermediateInfoDecimalRuleCannotEscapeIntoResourcesOrCatalogMetadata() throws {
        try NativeExecutionLane.queue.sync {
            let (input, plans, raw) = try Self.decimalRaw()
            try Self.prove([input], plans, [raw])
            for catalog in [false, true] {
                var source = try T048ConservationPDF(input.bytes), candidate = try T048ConservationPDF(raw)
                if catalog {
                    try source.appendDictionaryEntry("/Metadata << /Number 0.010 >>", object: source.root)
                    try candidate.appendDictionaryEntry("/Metadata << /Number 0.010 >>", object: candidate.root)
                } else {
                    try source.addResourceEntry("/ProofNumber 0.010", on: source.pages[2])
                    try candidate.addResourceEntry("/ProofNumber 0.010", on: candidate.pages[0])
                }
                let control = Self.rebinding(input, bytes: try source.pdf())
                try Self.prove([control], plans, [candidate.pdf()]) // Same extra key/value is supported.
                let object = try (catalog ? candidate.root : candidate.pages[0])
                try candidate.replace(catalog ? "/Number 0\\.010" : "/ProofNumber 0\\.010", object: object,
                    with: catalog ? "/Number .01" : "/ProofNumber .01")
                XCTAssertThrowsError(try Self.prove([control], plans, [candidate.pdf()])) { XCTAssertEqual(($0 as NSError).code, 9) }
            }
            var source = try T048ConservationPDF(input.bytes), candidate = try T048ConservationPDF(raw)
            try source.setPlainContents("q 0.010 0 0 1 0 0 cm Q\n", on: source.pages[2])
            try candidate.setPlainContents("q 0.010 0 0 1 0 0 cm Q\n", on: candidate.pages[0])
            let control = Self.rebinding(input, bytes: try source.pdf())
            try Self.prove([control], plans, [candidate.pdf()])
            try candidate.setPlainContents("q .01 0 0 1 0 0 cm Q\n", on: candidate.pages[0])
            XCTAssertThrowsError(try Self.prove([control], plans, [candidate.pdf()])) { XCTAssertEqual(($0 as NSError).code, 9) }
        }
    }

    nonisolated func testIntermediateInfoSharedIndirectRolesRefuseEvenAfterEarlierInfoVisit() throws {
        try NativeExecutionLane.queue.sync {
            let (input, plans, raw) = try Self.decimalRaw()
            try Self.prove([input], plans, [raw])
            // Info is proved before pages. A global visited shortcut must not
            // launder the same scalar when Resources reaches it later.
            for token in [".01", "0.010"] {
                var source = try T048ConservationPDF(input.bytes), candidate = try T048ConservationPDF(raw)
                try source.shareInfoNumberWithResources("0.010", on: source.pages[2])
                try candidate.shareInfoNumberWithResources(token, on: candidate.pages[0])
                let control = Self.rebinding(input, bytes: try source.pdf())
                // Conservative supported profile: shared roles refuse even
                // without lexical drift; no false claim of a positive here.
                XCTAssertThrowsError(try Self.prove([control], plans, [candidate.pdf()])) { XCTAssertEqual(($0 as NSError).code, 9) }
            }
        }
    }

    nonisolated func testIntermediateInfoDecimalEquivalenceKeepsAliasBijection() throws {
        try NativeExecutionLane.queue.sync {
            let (input, plans, raw) = try Self.decimalRaw()
            try Self.prove([input], plans, [raw])
            for distinct in [false, true] {
                var source = try T048ConservationPDF(input.bytes), candidate = try T048ConservationPDF(raw)
                try source.setInfoAliases(distinct: distinct, token: "0.010")
                try candidate.setInfoAliases(distinct: distinct, token: ".01")
                let control = Self.rebinding(input, bytes: try source.pdf())
                try Self.prove([control], plans, [candidate.pdf()])
                try candidate.setInfoAliases(distinct: !distinct, token: ".01")
                XCTAssertThrowsError(try Self.prove([control], plans, [candidate.pdf()])) { XCTAssertEqual(($0 as NSError).code, 9) }
            }
        }
    }

    nonisolated func testFinalMetadataDecimalLexicalDriftStillFailsStrictVerifier() throws {
        try NativeExecutionLane.queue.sync {
            let (input, plans, raw) = try Self.decimalRaw()
            try Self.prove([input], plans, [raw])
            let output = try XCTUnwrap(LDUPdfNativeStage.transformPagesConserving([input], plans: plans, safePoint: { true }).first)
            let request = try Self.request(T048Wire.reorder, bytes: [input.bytes])
            try PageTransformVerifier.verify(candidate: output, sourceBytes: [input.bytes], request: request, outputIndex: 0)
            var graph = try T048ConservationPDF(output)
            XCTAssertEqual(try graph.infoNumber, "0.010")
            // Prove the fixture's physical rewrite itself passes before making
            // the one-token mutant, so an xref gate cannot certify this test.
            try PageTransformVerifier.verify(candidate: graph.pdf(), sourceBytes: [input.bytes], request: request, outputIndex: 0)
            try graph.setInfoNumber(".01")
            XCTAssertThrowsError(try PageTransformVerifier.verify(candidate: graph.pdf(), sourceBytes: [input.bytes],
                request: request, outputIndex: 0)) { XCTAssertEqual(($0 as? OperationError)?.code, .fidelityRequiresReview) }
        }
    }

    nonisolated func testAggregatedInterleavedRawAliasesRejectSplitsAndReverseMerges() throws {
        try NativeExecutionLane.queue.sync {
            let f = T048SyntheticPDF.self
            let inputs = [try Self.input(f.pdf(f.a), required: 24), try Self.input(f.pdf(f.b), required: 16)]
            let bindings = [(0, 0, true), (0, 1, false), (1, 1, false), (0, 1, false),
                            (1, 1, false), (0, 1, true), (0, 2, true), (0, 3, true)]
            let plan = LDUPdfPagePlan(pages: bindings.map { source, ordinal, retained in
                let page = source == 0 ? f.a[ordinal] : f.b[ordinal]
                return LDUPdfPageOccurrence(source: source, ordinal: ordinal, media: Self.rect(page.media), crop: Self.rect(page.crop),
                    rotation: page.rotation, change: .unchanged, retained: retained)
            }, retainPrimaryOrder: true)
            let raw = try LDUPdfNativeStage.transformPages(inputs, plans: [plan], safePoint: { true })
            try Self.prove(inputs, [plan], raw) // Actual raw must prove BEFORE conservation.
            let graph = try T048ConservationPDF(XCTUnwrap(raw.first)), pages = try graph.pages
            let aFont = try graph.reference("F1", object: pages[0]), bFont = try graph.reference("F1", object: pages[2])
            XCTAssertNotEqual(aFont, bFont) // Both Helvetica, distinct selected sources.
            for index in [1, 3, 5, 6, 7] { XCTAssertEqual(try graph.reference("F1", object: pages[index]), aFont) }
            XCTAssertEqual(try graph.reference("F1", object: pages[4]), bFont)
            let aContent = try graph.reference("Contents", object: pages[1])
            for index in [3, 5] { XCTAssertEqual(try graph.reference("Contents", object: pages[index]), aContent) }
            XCTAssertEqual(try graph.reference("Contents", object: pages[2]), try graph.reference("Contents", object: pages[4]))
            var splitFont = graph; try splitFont.cloneFont(on: pages[3])
            var splitContent = graph; try splitContent.cloneContents(on: pages[3])
            var mergeFont = graph
            try mergeFont.replace("/F1\\s*\\d+\\s+0\\s+R", object: pages[2], with: "/F1 \(aFont) 0 R")
            for mutant in [splitFont, splitContent, mergeFont] {
                XCTAssertThrowsError(try Self.prove(inputs, [plan], [mutant.pdf()])) { XCTAssertEqual(($0 as NSError).code, 9) }
            }
        }
    }

    nonisolated func testAggregatedImportsKeepEqualDistinctFontsWithinAndAcrossInputs() throws {
        try NativeExecutionLane.queue.sync {
            let recipe = try XCTUnwrap(T048RawTransform.recipes.first { $0.name == "merge" })
            var inputs = try recipe.inspectedInputs(), source = try T048ConservationPDF(inputs[0].bytes)
            try source.cloneFont(on: source.pages[1])
            inputs[0] = Self.rebinding(inputs[0], bytes: try source.pdf())
            let plans = recipe.plans(), raw = try LDUPdfNativeStage.transformPages(inputs, plans: plans, safePoint: { true })
            try Self.prove(inputs, plans, raw)
            let graph = try T048ConservationPDF(XCTUnwrap(raw.first)), pages = try graph.pages
            let bFont = try graph.reference("F1", object: pages[0]), aFont = try graph.reference("F1", object: pages[2])
            let distinctA = try graph.reference("F1", object: pages[3])
            XCTAssertNotEqual(aFont, bFont); XCTAssertNotEqual(distinctA, aFont); XCTAssertNotEqual(distinctA, bFont)
            XCTAssertEqual(try graph.reference("F1", object: pages[1]), bFont)
            XCTAssertEqual(try graph.reference("F1", object: pages[4]), aFont)
            XCTAssertEqual(try graph.reference("Contents", object: pages[2]), try graph.reference("Contents", object: pages[4]))
            for (page, mergedFont) in [(pages[3], aFont), (pages[0], aFont)] {
                var mutant = graph
                try mutant.replace("/F1\\s*\\d+\\s+0\\s+R", object: page, with: "/F1 \(mergedFont) 0 R")
                XCTAssertThrowsError(try Self.prove(inputs, plans, [mutant.pdf()])) { XCTAssertEqual(($0 as NSError).code, 9) }
            }
        }
    }

    private nonisolated static func decimalRaw() throws -> (LDUPdfPageInput, [LDUPdfPagePlan], Data) {
        let info = "<< /Title (T048 original) /Private << /Token (retained) /Number 0.010 >> >>"
        let bytes = T048VerifierPDF.pdf(T048SyntheticPDF.a, info: info, ids: "[<00112233><44556677>]")
        let input = try Self.input(bytes, required: 8), plans = try XCTUnwrap(T048RawTransform.recipes.first).plans()
        let raw = try XCTUnwrap(LDUPdfNativeStage.transformPages([input], plans: plans, safePoint: { true }).first)
        return (input, plans, raw)
    }
    private nonisolated static func rebinding(_ input: LDUPdfPageInput, bytes: Data) -> LDUPdfPageInput {
        LDUPdfPageInput(bytes: bytes, pageCount: input.pageCount, authoredPermissions: input.authoredPermissions,
            requiredPermissions: input.requiredPermissions)
    }
    private nonisolated static func prove(_ inputs: [LDUPdfPageInput], _ plans: [LDUPdfPagePlan], _ raw: [Data]) throws {
        try LDUPdfPageConservationQualification.verify(inputs, plans: plans, candidates: raw, safePoint: { true })
    }
    private nonisolated static func captureDiagnostic(_ name: String, inputs: [Data], raw: [Data]) throws {
        let root = try physicalTestTemporaryDirectory().appendingPathComponent("T048-" + name + "-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var lines = ["UNQUALIFIED actual native diagnostic; not feature acceptance"]
        for (kind, values) in [("input", inputs), ("raw", raw)] {
            for (index, data) in values.enumerated() {
                let file = kind + "-\(index).pdf", url = root.appendingPathComponent(kind + "-\(index).pdf")
                try data.write(to: url, options: .withoutOverwriting)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                lines.append(T048Wire.hash(data) + "  " + file)
            }
        }
        try Data(lines.joined(separator: "\n").utf8).write(to: root.appendingPathComponent("UNQUALIFIED.txt"), options: .withoutOverwriting)
        print("T048 diagnostic \(name): \(root.path)")
    }
    private nonisolated static func input(_ data: Data, required: UInt32) throws -> LDUPdfPageInput {
        let facts = try LDUPdfNativeStage.inspect(data, password: nil)
        return LDUPdfPageInput(bytes: data, pageCount: try XCTUnwrap(facts["pageCount"] as? NSNumber).intValue,
            authoredPermissions: try XCTUnwrap(facts["authoredPermissions"] as? NSNumber).uint32Value, requiredPermissions: required)
    }
    private nonisolated static func request(_ command: PageCommand, bytes: [Data]) throws -> FoundationStageRequest {
        let descriptors = T048Wire.descriptors(bytes, identities: bytes.indices.map { Data(repeating: UInt8($0 + 1), count: 16) })
        return try T048Wire.decode(T048Wire.proposal(command, descriptors: descriptors))
    }
    private nonisolated static func rect(_ endpoints: [Int]) -> CGRect {
        CGRect(x: Double(endpoints[0]), y: Double(endpoints[1]), width: Double(endpoints[2] - endpoints[0]), height: Double(endpoints[3] - endpoints[1]))
    }
    private nonisolated static func assertRender(_ data: Data, literal: [T048SyntheticPDF.Page]) throws {
        let actual = try XCTUnwrap(PDFDocument(data: data)), reference = try XCTUnwrap(PDFDocument(data: T048SyntheticPDF.pdf(literal)))
        XCTAssertEqual(actual.pageCount, literal.count)
        for index in literal.indices {
            let page = try XCTUnwrap(actual.page(at: index)), expected = try XCTUnwrap(reference.page(at: index))
            XCTAssertEqual(try raster(XCTUnwrap(page.pageRef)), try raster(XCTUnwrap(expected.pageRef)))
        }
    }
    private nonisolated static func raster(_ page: CGPDFPage) throws -> Data {
        var data = Data(count: 160 * 160 * 4)
        try data.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: 160, height: 160, bitsPerComponent: 8,
                bytesPerRow: 640, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 160, height: 160))
            context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: 160, height: 160), rotate: 0, preserveAspectRatio: true))
            context.drawPDFPage(page)
        }
        return data
    }
    #endif
}
