import CryptoKit
import CoreGraphics
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// Only the production verifier is shared with this target. Service checks use
/// the real worker RPC; raw capture uses the existing call-local native bridge.
/// None of these authored checks has been executed by the source author.
@MainActor final class PageTransformVerifierTests: XCTestCase {
    #if DEBUG && T035_TEST_HOST
    nonisolated func testIndependentLiteralReorderPositiveAndCountOrderContentGeometryLosses() throws {
        try NativeExecutionLane.queue.sync {
            let f = T048SyntheticPDF.self, source = f.pdf(f.a)
            let request = try T048VerifierRequest.make(.reorder(selection: T048VerifierRequest.a([2, 0, 3, 1])), bytes: [source])
            let expected = [f.a3, f.a1, f.a4, f.a2]
            try PageTransformVerifier.verify(candidate: f.pdf(expected), sourceBytes: [source], request: request, outputIndex: 0)
            let contentLoss = T048SyntheticPDF.Page(label: "wrong", media: f.a3.media, crop: f.a3.crop, rotation: f.a3.rotation, markerWidth: f.a3.markerWidth)
            let mutants = [f.pdf([f.a1, f.a3, f.a4, f.a2]), f.pdf(Array(expected.dropLast())),
                f.pdf([contentLoss, f.a1, f.a4, f.a2]), f.pdf([f.a3.changed(rotation: 90), f.a1, f.a4, f.a2])]
            for mutant in mutants {
                XCTAssertThrowsError(try PageTransformVerifier.verify(candidate: mutant, sourceBytes: [source], request: request, outputIndex: 0)) {
                    XCTAssertEqual(($0 as? OperationError)?.code, .fidelityRequiresReview)
                }
            }
        }
    }

    nonisolated func testOriginalInfoAbsencePresencePrivateAndTrailerIDsAreNeverWaived() throws {
        try NativeExecutionLane.queue.sync {
            let pages = T048SyntheticPDF.a
            let metadata = "<< /Title (T048 synthetic) /Private << /Token (retained) /Number 0.010 >> >>"
            let ids = "[<00112233><44556677>]"
            for (info, identifiers) in [(nil, nil), (metadata, ids)] as [(String?, String?)] {
                let source = T048VerifierPDF.pdf(pages, info: info, ids: identifiers)
                let request = try T048VerifierRequest.make(.reorder(selection: T048VerifierRequest.a([2, 0, 3, 1])), bytes: [source])
                let ordered = [pages[2], pages[0], pages[3], pages[1]]
                try PageTransformVerifier.verify(candidate: T048VerifierPDF.pdf(ordered, info: info, ids: identifiers),
                    sourceBytes: [source], request: request, outputIndex: 0)
                let mutants = [T048VerifierPDF.pdf(ordered, info: info == nil ? metadata : nil, ids: identifiers),
                    T048VerifierPDF.pdf(ordered, info: info, ids: identifiers == nil ? ids : nil),
                    T048VerifierPDF.pdf(ordered, info: info, ids: "[<00112233><44556678>]")]
                for mutant in mutants {
                    XCTAssertThrowsError(try PageTransformVerifier.verify(candidate: mutant, sourceBytes: [source], request: request, outputIndex: 0)) {
                        XCTAssertEqual(($0 as? OperationError)?.code, .fidelityRequiresReview)
                    }
                }
            }
        }
    }

    nonisolated func testEncodedStreamAndSharedUnusedResourceAliasLossesIndependentlyRefuse() throws {
        try NativeExecutionLane.queue.sync {
            let pages = T048SyntheticPDF.a, source = T048VerifierPDF.pdf(pages)
            let request = try T048VerifierRequest.make(.reorder(selection: T048VerifierRequest.a([2, 0, 3, 1])), bytes: [source])
            let ordered = [pages[2], pages[0], pages[3], pages[1]]
            try PageTransformVerifier.verify(candidate: T048VerifierPDF.pdf(ordered), sourceBytes: [source], request: request, outputIndex: 0)
            // One changes transport while retaining decoded paint; the other
            // splits a shared unused font into two equal dictionaries.
            for mutant in [T048VerifierPDF.pdf(ordered, compressed: true), T048VerifierPDF.pdf(ordered, cloneFont: true)] {
                XCTAssertThrowsError(try PageTransformVerifier.verify(candidate: mutant, sourceBytes: [source], request: request, outputIndex: 0)) {
                    XCTAssertEqual(($0 as? OperationError)?.code, .fidelityRequiresReview)
                }
            }
        }
    }

    func testDuplicateGeometrySelectionAppliesOnceAndRPCRejectsInvalidCropResize() async throws {
        try NativeExecutionLane.queue.sync {
            let f = T048SyntheticPDF.self, source = f.pdf(f.a)
            let rotate = try T048VerifierRequest.make(.rotate(selection: T048VerifierRequest.a([1, 1]), degrees: 90), bytes: [source])
            try PageTransformVerifier.verify(candidate: f.pdf([f.a1, f.a2.changed(rotation: 180), f.a3, f.a4]),
                sourceBytes: [source], request: rotate, outputIndex: 0)
            XCTAssertThrowsError(try PageTransformVerifier.verify(candidate: f.pdf([f.a1, f.a2.changed(rotation: 270), f.a3, f.a4]),
                sourceBytes: [source], request: rotate, outputIndex: 0)) {
                XCTAssertEqual(($0 as? OperationError)?.code, .fidelityRequiresReview)
            }
        }
        for command in [PageCommand.crop(selection: T048Wire.a([1]), cropBox: .init(x: 300, y: 400, width: 50, height: 60)),
            .resize(selection: T048Wire.a([1]), mediaBox: .init(x: 0, y: 0, width: 40, height: 50))] {
            try await rpcRefusal(command, code: .unsupportedContent)
        }
    }

    nonisolated func testRawCaptureTenTransformsIsExecutionOnlyAndNeverWaivesVerifier() throws {
        try NativeExecutionLane.queue.sync {
            let root = try physicalTestTemporaryDirectory().appendingPathComponent("T048-raw-unqualified-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let logURL = root.appendingPathComponent("UNQUALIFIED.txt")
            guard FileManager.default.createFile(atPath: logURL.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw OperationError(code: .verificationFailed)
            }
            let log = try FileHandle(forWritingTo: logURL)
            defer { try? log.close() }
            func record(_ line: String) throws { try log.write(contentsOf: Data((line + "\n").utf8)) }
            try record("RAW EXECUTION ONLY; no RPC mapping, publication or feature qualification")
            print("T048 test-local raw candidates (UNQUALIFIED): \(root.path)")
            for recipe in T048RawTransform.recipes {
                let request = try T048Wire.admit(recipe.command)
                let inputs = recipe.bytes
                for (index, data) in inputs.enumerated() {
                    let file = recipe.name + "-input-\(index).pdf"
                    let url = root.appendingPathComponent(file)
                    try data.write(to: url, options: .withoutOverwriting)
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                    try record(T048Wire.hash(data) + "  " + file)
                }
                let outputs: [Data]
                do {
                    outputs = try LDUPdfNativeStage.transformPages(try recipe.inspectedInputs(), plans: recipe.plans(), safePoint: { true })
                } catch {
                    try record(recipe.name + ": native FAILED before raw capture; NSError code \((error as NSError).code)")
                    XCTFail(recipe.name + ": actual native capture required")
                    continue // Attempt every other operation; this test remains failed.
                }
                // Save ALL real returned bytes before the strict verifier or
                // literal-output assertions can reject them. No replacement bytes.
                XCTAssertEqual(outputs.count, recipe.groups.count)
                try record(recipe.name + ": native returned \(outputs.count) raw outputs; expected \(recipe.groups.count); feature UNQUALIFIED")
                for (index, data) in outputs.enumerated() {
                    let file = recipe.name + "-\(index).pdf"
                    let url = root.appendingPathComponent(file)
                    try data.write(to: url, options: .withoutOverwriting)
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                    try record(T048Wire.hash(data) + "  " + file)
                }
                for (index, data) in outputs.enumerated() {
                    XCTAssertFalse(data.isEmpty)
                    if recipe.groups.indices.contains(index) {
                        do { try recipe.assertLiteralOutput(data, outputIndex: index) }
                        catch {
                            try record(recipe.name + "-\(index): literal output inspection FAILED; feature NOT PASS")
                            XCTFail(recipe.name + ": literal fixture readback failed \(error)")
                        }
                    }
                    do {
                        try PageTransformVerifier.verify(candidate: data, sourceBytes: inputs, request: request, outputIndex: index)
                        try record(recipe.name + "-\(index): independent verifier accepted; RPC/feature UNQUALIFIED")
                    } catch let error as OperationError where error.code == .fidelityRequiresReview {
                        try record(recipe.name + "-\(index): BLOCKED fidelityRequiresReview; feature NOT PASS")
                    } catch {
                        try record(recipe.name + "-\(index): verifier FAILED; feature NOT PASS")
                        XCTFail(recipe.name + ": unexpected verifier error \(error)")
                    }
                }
            }
            // Deliberately retained test-owned captures for parent's forensic
            // qualification. No source, stage/publication or production file IO.
        }
    }

    nonisolated func testVerifierCancellationAfterActualNativeCaptureCannotCertifyCandidate() throws {
        try NativeExecutionLane.queue.sync {
            let recipe = try XCTUnwrap(T048RawTransform.recipes.first)
            let outputs = try LDUPdfNativeStage.transformPages(try recipe.inspectedInputs(), plans: recipe.plans(), safePoint: { true })
            XCTAssertEqual(outputs.count, 1)
            let captured = try XCTUnwrap(outputs.first)
            XCTAssertFalse(captured.isEmpty)
            let request = try T048Wire.admit(recipe.command)
            XCTAssertThrowsError(try PageTransformVerifier.verify(candidate: captured, sourceBytes: recipe.bytes,
                request: request, outputIndex: 0, safePoint: { throw OperationError(code: .cancelled) })) {
                XCTAssertEqual(($0 as? OperationError)?.code, .cancelled)
            }
        }
    }

    func testRPCEachSourceAuthoredFlagsAndSameSourcePermissionConjunction() async throws {
        let protected = try NativeExecutionLane.queue.sync {
            let f = T048SyntheticPDF.self
            func protect(_ bytes: Data, flags: Int) throws -> Data {
                let document = try XCTUnwrap(PDFDocument(data: bytes))
                return try XCTUnwrap(document.dataRepresentation(options: [
                    PDFDocumentWriteOption.ownerPasswordOption.rawValue: "T048-direct-owner",
                    PDFDocumentWriteOption.userPasswordOption.rawValue: "T048-direct-user",
                    PDFDocumentWriteOption.accessPermissionsOption.rawValue: NSNumber(value: flags)]))
            }
            return (try protect(f.pdf(f.b), flags: 8), try protect(f.pdf(f.a), flags: 8), try protect(f.pdf(f.a), flags: 16))
        }
        let credential = try EphemeralPDFCredential(password: "T048-direct-owner")
        // B's authored policy must be inspected through the real worker; A's
        // unrestricted policy cannot authorize B, even with B's owner password.
        try await rpcRefusal(.insert(sources: [T048Wire.b([1])], at: 1), code: .permissionDenied,
            sourceB: protected.0, credential: credential)
        for source in [protected.1, protected.2] { // edit-only lacks copy; copy-only lacks edit.
            try await rpcRefusal(.insert(sources: [T048Wire.a([1, 1])], at: 1), code: .permissionDenied,
                sourceA: source, credential: credential)
        }
        // Copy policy permits extraction, but encrypted output remains an
        // explicitly unsupported profile. This is a refusal, not delivery.
        try await rpcRefusal(.extract(selection: T048Wire.a([1])), code: .unsupportedContent,
            sourceA: protected.2, credential: credential)
    }

    func testOutputPageCapAndRPCSecondarySourceHashAreBoundBeforeAuthoring() async throws {
        _ = try T048Wire.admit(T048Wire.reorder)
        XCTAssertThrowsError(try T048Wire.admit(.split(groups: Array(repeating: T048Wire.a([0, 1, 2, 3]), count: 251)))) {
            XCTAssertEqual(($0 as? OperationError)?.code, .resourceLimit)
        }
        try await rpcRefusal(.insert(sources: [T048Wire.b([1])], at: 1), code: .sourceChanged, changedB: true)
    }

    func testAmbiguousReplacementAndRPCSignedConsentStillBlockUnqualifiedProfiles() async throws {
        _ = try T048Wire.admit(T048Wire.reorder)
        for command in [PageCommand.replace(selection: T048Wire.a([0, 2]), sources: [T048Wire.b([0, 1])]),
            .replace(selection: T048Wire.a([1, 2]), sources: [T048Wire.b([1])])] {
            XCTAssertThrowsError(try T048Wire.admit(command)) {
                XCTAssertEqual(($0 as? OperationError)?.code, .unsupportedContent)
            }
        }
        try await rpcRefusal(T048Wire.reorder, code: .fidelityRequiresReview,
            sourceA: T048SyntheticPDF.pdf(T048SyntheticPDF.a, signed: true), signedConsent: true)
    }

    nonisolated func testBorrowedNativeCancellationClosesBeforeSubsequentInspection() throws {
        try NativeExecutionLane.queue.sync {
            let f = T048SyntheticPDF.self, bytes = f.pdf(f.a)
            let facts = try LDUPdfNativeStage.inspect(bytes, password: nil)
            let flags = try XCTUnwrap(facts["authoredPermissions"] as? NSNumber).uint32Value
            let input = LDUPdfPageInput(bytes: bytes, pageCount: 4, authoredPermissions: flags, requiredPermissions: 8)
            let pages = [2, 0, 3, 1].map { ordinal in
                let p = f.a[ordinal]
                return LDUPdfPageOccurrence(source: 0, ordinal: ordinal,
                    media: CGRect(x: Double(p.media[0]), y: Double(p.media[1]), width: Double(p.media[2] - p.media[0]), height: Double(p.media[3] - p.media[1])),
                    crop: CGRect(x: Double(p.crop[0]), y: Double(p.crop[1]), width: Double(p.crop[2] - p.crop[0]), height: Double(p.crop[3] - p.crop[1])), rotation: p.rotation, change: .unchanged, retained: true)
            }
            var points = 0
            XCTAssertThrowsError(try LDUPdfNativeStage.transformPages([input], plans: [LDUPdfPagePlan(pages: pages, retainPrimaryOrder: false)], safePoint: {
                points += 1; return points < 4
            })) { XCTAssertEqual(($0 as NSError).code, 3) }
            XCTAssertEqual(points, 4)
            XCTAssertEqual((try LDUPdfNativeStage.inspect(bytes, password: nil)["pageCount"] as? NSNumber)?.intValue, 4)
        }
    }

    /// Fixture transport only: all inspection, authored permission decisions,
    /// transform dispatch and verification remain inside the actual worker.
    private func rpcRefusal(_ command: PageCommand, code: OperationErrorCode,
        sourceA: Data? = nil, sourceB: Data? = nil, credential: EphemeralPDFCredential? = nil,
        changedB: Bool = false, signedConsent: Bool = false) async throws {
        _ = try T048Wire.admit(T048Wire.reorder) // Admission failure must fail outside the refusal catch.
        let files = try await Task.detached {
            try T048RPCFixture.make(command: command, sourceA: sourceA, sourceB: sourceB)
        }.value
        let client = DocumentWorkerClient()
        var didChangeB = false
        do {
            let decoded = try T048Wire.decode(T048Wire.proposal(command, descriptors: files.descriptors, stage: files.stageDescriptor))
            let request: FoundationStageRequest
            if signedConsent {
                let consent = FoundationSignatureConsent(SignatureInvalidationConsent(acknowledging: .init(
                    request: decoded.transport.operation, input: decoded.transport.sources[0].revision, action: .edit)))
                var acknowledged = FoundationStageRequest(transport: decoded.transport, manifest: decoded.manifest,
                    phase: .pageTransform, consent: consent)
                acknowledged.pageTransform = decoded.pageTransform
                try acknowledged.validate()
                request = acknowledged
            } else { request = decoded }
            if changedB {
                try await Task.detached { try T048RPCFixture.changeB(files) }.value
                didChangeB = true
            }
            do {
                let reply = try await client.execute(request, credential: credential, sources: files.sources, stages: [files.stage])
                XCTAssertTrue(client.foundationDrained)
                try reply.validate(for: request)
                XCTAssertEqual(reply.error?.code, code)
                XCTAssertNil(reply.stage)
                XCTAssertNil(reply.pageTransform)
            } catch {
                XCTAssertTrue(client.foundationDrained, "Terminal worker refusal must drain")
                XCTAssertEqual((error as? OperationError)?.code, code)
            }
            let empty = try await Task.detached { try files.stageBytes().isEmpty }.value
            XCTAssertTrue(empty, "Real RPC refusal must leave no staged candidate")
        } catch {
            client.close()
            let changed = didChangeB
            try await Task.detached { try T048RPCFixture.finish(files, changedB: changed) }.value
            throw error // Setup/admission errors cannot satisfy a service refusal.
        }
        client.close()
        let changed = didChangeB
        try await Task.detached { try T048RPCFixture.finish(files, changedB: changed) }.value
    }
    #endif
}

private nonisolated enum T048RPCFixture {
    static func make(command: PageCommand, sourceA: Data?, sourceB: Data?) throws -> T048Files {
        let files = try T048Files.make(a: sourceA ?? T048SyntheticPDF.pdf(T048SyntheticPDF.a), usesB: T048Wire.usesB(command))
        guard let sourceB else { return files }
        do {
            guard files.originals.count == 2 else { throw OperationError(code: .verificationFailed) }
            try sourceB.write(to: files.root.appendingPathComponent("source-1.pdf"))
            let originals = [files.originals[0], sourceB]
            return T048Files(root: files.root, originals: originals, sources: files.sources, stage: files.stage,
                descriptors: T048Wire.descriptors(originals, identities: try files.sources.map { try T048Files.identity($0.fileDescriptor) }),
                stageDescriptor: files.stageDescriptor)
        } catch {
            for source in files.sources { try? source.close() }; try? files.stage.close()
            try? FileManager.default.removeItem(at: files.root)
            throw error
        }
    }
    static func changeB(_ files: T048Files) throws {
        guard files.originals.count == 2 else { throw OperationError(code: .verificationFailed) }
        var changed = files.originals[1]; changed.append(10)
        try changed.write(to: files.root.appendingPathComponent("source-1.pdf"))
    }
    static func finish(_ files: T048Files, changedB: Bool) throws {
        var expected = files.originals
        if changedB { expected[1].append(10) }
        let observed = T048Files(root: files.root, originals: expected, sources: files.sources, stage: files.stage,
            descriptors: files.descriptors, stageDescriptor: files.stageDescriptor)
        try observed.finish(changed: false)
    }
}

private nonisolated enum T048VerifierRequest {
    static func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "48100000-0000-0000-0000-%012d", n))! }
    static let aBinding = OperationSourceBinding(sessionID: .init(rawValue: id(1)), revisionID: .init(rawValue: id(11)))
    static let bBinding = OperationSourceBinding(sessionID: .init(rawValue: id(2)), revisionID: .init(rawValue: id(12)))
    static let aIDs = (101...104).map { PageID(rawValue: id($0)) }, bIDs = (201...202).map { PageID(rawValue: id($0)) }
    static func a(_ indices: [Int]) -> PageSelection { .init(source: aBinding, range: .init(pageIDs: indices.map { aIDs[$0] })) }
    static func b(_ indices: [Int]) -> PageSelection { .init(source: bBinding, range: .init(pageIDs: indices.map { bIDs[$0] })) }
    static func make(_ command: PageCommand, bytes: [Data]) throws -> FoundationStageRequest {
        let operation = OperationRequest(operationID: id(300), sessionID: aBinding.sessionID, expectedRevisionID: aBinding.revisionID,
            command: .pages(command: command), idempotencyKey: id(301), additionalSources: bytes.count == 2 ? [bBinding] : [])
        let sources = bytes.enumerated().map { i, data in
            let binding = i == 0 ? aBinding : bBinding
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            return WorkerSourceDescriptor(operationID: operation.operationID, sessionID: binding.sessionID,
                revision: .init(revisionID: binding.revisionID, contentHash: hash),
                identity: .init(resourceIdentifier: Data(repeating: UInt8(i + 1), count: 16), contentHash: hash), byteCount: Int64(data.count))
        }
        let transport = WorkerTransportRequest(schemaVersion: 1, operation: operation, sources: sources,
            stage: .init(stageID: id(302), resourceIdentifier: Data(repeating: 9, count: 16), byteLimit: WorkerTransportCodec.maximumStageBytes))
        var result = FoundationStageRequest(transport: transport, manifest: .init(pageIDs: aIDs), phase: .pageTransform)
        result.pageTransform = PageTransformCatalog(sources: sources.enumerated().map { i, s in
            PageMappingSource(binding: .init(sessionID: s.sessionID, revisionID: s.revision.revisionID), identity: s.identity,
                pageIDs: i == 0 ? aIDs : bIDs, selectedPageIDs: nil)
        })
        try result.validate(); return result
    }
}
