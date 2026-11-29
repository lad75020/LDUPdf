import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import ImageIO
import PDFKit
import XCTest
@testable import LDUPdf

#if DEBUG
/// Genuine signed-XPC T021 composition. Never calls/compiles the worker leaf in
/// the host, manufactures a successful review/receipt, or treats refusal as success.
@MainActor final class SignedRedactionQualificationTests: XCTestCase {
    func testInlineImageDecoderProfilesRefuseWithoutReviewStageOrPublication() async throws {
        for (filter, split) in [("", false), ("/F /Fl", false), ("/F /T021Unsupported", false), ("/F /Fl", true)] {
            try await withFiles(bytes: RedactionSourceStreamTests.inlineFixture(filter: filter, splitMarker: split), pages: 1) { files, client in
                var request = try files.prepare()
                request.redaction?.request.regions = [.init(pageID: files.manifest.pageIDs[0].rawValue,
                    rect: .init(x: 8, y: 8, width: 4, height: 4))]
                try await self.refused(request, files: files, client: client, code: .unsupportedContent)
            }
        }
    }

    func testPrepareRequiresCompleteTypedReviewNoStageAndRealSignedDrain() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            XCTAssertEqual(review.request, try files.independent())
            XCTAssertEqual(review.geometry.map(\.pageID), files.manifest.pageIDs.map(\.rawValue))
            XCTAssertEqual(review.pages.map(\.pageID), files.manifest.pageIDs.map(\.rawValue))
            XCTAssertEqual(review.losses, FoundationRedactionWire.losses)
            XCTAssertTrue(review.pages.allSatisfy { !$0.sanitizedPNG.isEmpty && $0.sanitizedPixelSHA256.count == 32 })
            XCTAssertEqual(review.request.render.edgeMarginPixels, 2)
            XCTAssertEqual(review.request.render.dpi, 72)
            let readback1 = try await files.stageBytes()
            XCTAssertEqual(readback1, Data())
        }
    }

    func testApplyRequiresExactReceiptActualBytesAndRealSignedDrain() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            let request = try files.apply(review)
            let reply = try await client.execute(request, credential: nil, sources: [files.source], stages: [files.stage])
            XCTAssertNil(reply.error, "A refusal is not positive signed-worker qualification")
            try reply.validate(for: request)
            let receipt = try XCTUnwrap(reply.stage), verified = try XCTUnwrap(reply.redactionVerification)
            let bytes = try await files.stageBytes()
            XCTAssertEqual(reply.redactionReview, review)
            XCTAssertEqual(receipt.contentHash, SignedRedactionFiles.hash(bytes)); XCTAssertEqual(receipt.byteCount, Int64(bytes.count))
            XCTAssertEqual(verified.binding, try files.independent().binding)
            XCTAssertEqual(verified.pdfSHA256, Data(SHA256.hash(data: bytes)))
            XCTAssertEqual(verified.byteCount, bytes.count); XCTAssertEqual(verified.accountedByteCount, bytes.count)
            XCTAssertEqual(verified.objectCount, 8); XCTAssertEqual(verified.pages.map(\.pageID), review.request.pageIDs)
            try verified.validate(review: review, receipt: receipt)
            try self.imageOnlyAudit(bytes, review: review)
            self.assertDrained(client, operationID: files.transport.operation.operationID, handles: 2, wrote: true)
            let readback2 = try await files.sourceBytes()
            XCTAssertEqual(readback2, files.bytes)
            XCTAssertFalse(FileManager.default.fileExists(atPath: files.destination.path))
        }
    }

    func testActualSignedOutputMatchesIndependentSourceOutsideLiteralReviewedMask() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            let reply = try await client.execute(files.apply(review), credential: nil, sources: [files.source], stages: [files.stage])
            XCTAssertNil(reply.error); _ = try XCTUnwrap(reply.stage)
            let actual = try await files.stageBytes()
            // Frozen forensic fixture: page 0 mask x4/y4/w116/h112 + 2px outward,
            // clipped to displayed crop. Oracle exclusions are literal test values,
            // NEVER derived from producer masks/geometry.
            for index in 0..<2 {
                let source = try self.raster(files.bytes, index: index)
                let result = try self.raster(actual, index: index)
                XCTAssertEqual(source.width, result.width); XCTAssertEqual(source.height, result.height)
                for y in 0..<result.height { for x in 0..<result.width {
                    let masked = index == 0 && x >= 2 && x < min(result.width, 122) && y >= 2 && y < min(result.height, 118)
                    let offset = (y * result.width + x) * 4
                    let pixel = Array(result.rgba[offset..<offset + 3])
                    if masked { XCTAssertEqual(pixel, [0, 0, 0]) }
                    else { XCTAssertEqual(pixel, Array(source.rgba[offset..<offset + 3])) }
                } }
            }
        }
    }

    func testHostCoordinatorCreatesVerifiedArtifactThenActuallyPublishesNewCopy() async throws {
        try await withFiles { files, client in
            let (store, base) = try await files.importedStore()
            var disclosures = 0
            var acceptedReview: FoundationRedactionReview?
            var acceptedConsent: FoundationRedactionConsent?
            let candidate = try await FoundationStageCoordinator(client: client).prepareRedactionForQualification(
                store: store, sessionID: files.transport.operation.sessionID, expectedBase: base.revisionID,
                regions: files.regions, privateStageURL: files.hostStage) { review in
                    disclosures += 1
                    XCTAssertEqual(review.request.binding.baseRevisionID, base.revisionID.rawValue)
                    XCTAssertEqual(review.losses, FoundationRedactionWire.losses)
                    let consent = try files.consent(review)
                    acceptedReview = review; acceptedConsent = consent
                    return consent
                }
            XCTAssertEqual(disclosures, 1); XCTAssertEqual(candidate.base, base); XCTAssertEqual(candidate.manifest, files.manifest)
            let bytes = try Data(contentsOf: candidate.artifact.url)
            XCTAssertEqual(candidate.artifact.sha256, SignedRedactionFiles.hash(bytes))
            XCTAssertEqual(candidate.artifact.byteCount, Int64(bytes.count))
            XCTAssertTrue(client.foundationDrained)
            let published = try await files.publish(candidate.artifact)
            XCTAssertNil(published.backupURL); XCTAssertEqual(published.outputSHA256, candidate.artifact.sha256)
            XCTAssertEqual(try Data(contentsOf: files.destination), bytes)
            let readback3 = try await files.sourceBytes()
            XCTAssertEqual(readback3, files.bytes)
            let readback4 = try await store.snapshot(sessionID: files.transport.operation.sessionID).currentRevisionID
            XCTAssertEqual(readback4, base.revisionID)
            self.assertDrained(client, operationID: candidate.operation.operationID, handles: 2, wrote: true)
            // Retain exact synthetic published bytes, not a re-save, for the
            // independently frozen external forensic oracle after fixture teardown.
            var repository = URL(fileURLWithPath: #filePath)
            for _ in 0..<5 { repository.deleteLastPathComponent() }
            let captures = repository.appendingPathComponent("Documentation/Evidence/T021/signed-captures")
            try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let capture = captures.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: capture, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let review = try XCTUnwrap(acceptedReview), consent = try XCTUnwrap(acceptedConsent)
            let observation = try XCTUnwrap(client.lastFoundationObservationForQualification)
            let output = try Data(contentsOf: files.destination)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
            for (name, data) in [("source.pdf", files.bytes), ("published.pdf", output),
                ("review.json", try encoder.encode(review)), ("consent.json", try encoder.encode(consent)),
                ("observation.json", try encoder.encode(observation))] {
                try data.write(to: capture.appendingPathComponent(name), options: .withoutOverwriting)
            }
            let provenance: [String: Any] = ["sourceSHA256": SignedRedactionFiles.hash(files.bytes),
                "publishedSHA256": SignedRedactionFiles.hash(output), "operationID": candidate.operation.operationID.uuidString,
                "revisionID": base.revisionID.rawValue.uuidString, "workerPID": observation.processID,
                "runnerPID": getpid(), "cleanupComplete": observation.cleanupComplete,
                "publishedByteCount": output.count, "disclosures": disclosures, "signedXPC": true]
            try JSONSerialization.data(withJSONObject: provenance, options: [.sortedKeys, .prettyPrinted])
                .write(to: capture.appendingPathComponent("capture.json"), options: .withoutOverwriting)
            XCTAssertEqual(try Data(contentsOf: capture.appendingPathComponent("published.pdf")), output)
        }
    }

    func testOrdinaryRoundTripStillUsesSignedWorkerAndNoRedactionValues() async throws {
        // A separate simple source avoids conflating prototype-subset and ordinary fidelity.
        try await withFiles(bytes: SignedRedactionFiles.simplePDF(), pages: 1) { files, client in
            let reply = try await client.execute(files.request(.roundTrip), credential: nil, sources: [files.source], stages: [files.stage])
            XCTAssertNil(reply.error); XCTAssertNotNil(reply.stage)
            XCTAssertNil(reply.redactionReview); XCTAssertNil(reply.redactionVerification)
            let output = try await files.stageBytes()
            XCTAssertNoThrow(try FoundationStageHostIO.compare(files.bytes, output, credential: nil, pages: 1))
            self.assertDrained(client, operationID: files.transport.operation.operationID, handles: 2, wrote: true)
        }
    }

    func testOrdinaryPreservationComparatorRejectsActualRasterizedLoss() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            let reply = try await client.execute(files.apply(review), credential: nil, sources: [files.source], stages: [files.stage])
            XCTAssertNil(reply.error); _ = try XCTUnwrap(reply.stage)
            let actual = try await files.stageBytes()
            XCTAssertThrowsError(try FoundationStageHostIO.compare(files.bytes, actual, credential: nil, pages: 2)) {
                XCTAssertEqual(($0 as? OperationError)?.code, .fidelityRequiresReview)
            }
        }
    }

    func testMissingConsentRefusesWithoutStageOrPublication() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            var request = try files.apply(review)
            request.redaction?.consent = nil
            try await self.refused(request, files: files, client: client, code: .fidelityRequiresReview)
        }
    }

    func testMissingReviewRefusesWithoutStageOrPublication() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            var request = try files.apply(review)
            request.redaction?.review = nil
            try await self.refused(request, files: files, client: client, code: .fidelityRequiresReview)
        }
    }

    func testForgedReviewDigestConsentRefusesWithoutStageOrPublication() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            var request = try files.apply(review)
            request.redaction?.consent?.reviewedSHA256[0] ^= 1
            try await self.refused(request, files: files, client: client, code: .fidelityRequiresReview)
        }
    }

    func testMissingLossAcknowledgementRefusesWithoutStageOrPublication() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            var request = try files.apply(review)
            request.redaction?.consent?.acknowledgedLosses.removeLast()
            try await self.refused(request, files: files, client: client, code: .fidelityRequiresReview)
        }
    }

    func testDuplicateLossAcknowledgementRefusesWithoutStageOrPublication() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            var request = try files.apply(review)
            request.redaction?.consent?.acknowledgedLosses.append(.metadata)
            try await self.refused(request, files: files, client: client, code: .fidelityRequiresReview)
        }
    }

    func testForgedReviewPNGRefusesWithoutStageOrPublication() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            var request = try files.apply(review)
            request.redaction?.review?.pages[0].sanitizedPNG[0] ^= 1
            if let altered = request.redaction?.review { request.redaction?.consent = try files.forgedConsent(altered) }
            try await self.refused(request, files: files, client: client, code: .verificationFailed)
        }
    }

    func testForgedReviewPixelHashRefusesWithoutStageOrPublication() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            var request = try files.apply(review)
            request.redaction?.review?.pages[0].sanitizedPixelSHA256[0] ^= 1
            if let altered = request.redaction?.review { request.redaction?.consent = try files.forgedConsent(altered) }
            try await self.refused(request, files: files, client: client, code: .verificationFailed)
        }
    }

    func testForgedReviewGeometryRefusesWithoutStageOrPublication() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            var request = try files.apply(review)
            request.redaction?.review?.geometry[0].mediaBox.x += 1
            if let altered = request.redaction?.review { request.redaction?.consent = try files.forgedConsent(altered) }
            try await self.refused(request, files: files, client: client, code: .verificationFailed)
        }
    }

    func testForgedReviewMasksRefusesWithoutStageOrPublication() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            var request = try files.apply(review)
            request.redaction?.review?.pages[0].masks[0].x += 1
            if let altered = request.redaction?.review { request.redaction?.consent = try files.forgedConsent(altered) }
            try await self.refused(request, files: files, client: client, code: .verificationFailed)
        }
    }

    func testStaleReviewOperationBindingRefusesWithoutStageOrPublication() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            var request = try files.apply(review)
            request.redaction?.review?.request.binding.operationID = UUID()
            if let altered = request.redaction?.review { request.redaction?.consent = try files.forgedConsent(altered) }
            try await self.refused(request, files: files, client: client, code: .verificationFailed)
        }
    }

    func testStaleReviewRevisionBindingRefusesWithoutStageOrPublication() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            var request = try files.apply(review)
            request.redaction?.review?.request.binding.baseRevisionID = UUID()
            if let altered = request.redaction?.review { request.redaction?.consent = try files.forgedConsent(altered) }
            try await self.refused(request, files: files, client: client, code: .verificationFailed)
        }
    }

    func testStaleReviewSourceHashBindingRefusesWithoutStageOrPublication() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            var request = try files.apply(review)
            request.redaction?.review?.request.binding.baseSHA256[0] ^= 1
            if let altered = request.redaction?.review { request.redaction?.consent = try files.forgedConsent(altered) }
            try await self.refused(request, files: files, client: client, code: .verificationFailed)
        }
    }

    func testReorderedReviewPagesRefusesWithoutStageOrPublication() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            var request = try files.apply(review)
            request.redaction?.review?.pages.reverse()
            if let altered = request.redaction?.review { request.redaction?.consent = try files.forgedConsent(altered) }
            try await self.refused(request, files: files, client: client, code: .verificationFailed)
        }
    }

    func testReorderedIndependentPageOrderRefusesWithoutStageOrPublication() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            var request = try files.apply(review)
            request.redaction?.request.pageIDs.reverse()
            try await self.refused(request, files: files, client: client, code: .revisionConflict)
        }
    }

    func testForgedIndependentOperationRefusesWithoutStageOrPublication() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            var request = try files.apply(review)
            request.redaction?.request.binding.operationID = UUID()
            try await self.refused(request, files: files, client: client, code: .revisionConflict)
        }
    }

    func testForgedIndependentRevisionRefusesWithoutStageOrPublication() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            var request = try files.apply(review)
            request.redaction?.request.binding.baseRevisionID = UUID()
            try await self.refused(request, files: files, client: client, code: .revisionConflict)
        }
    }

    func testForgedIndependentSourceHashRefusesWithoutStageOrPublication() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            var request = try files.apply(review)
            request.redaction?.request.binding.baseSHA256[0] ^= 1
            try await self.refused(request, files: files, client: client, code: .revisionConflict)
        }
    }

    func testChangedRegionsWithOldConsentRefusesWithoutStageOrPublication() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            var request = try files.apply(review)
            request.redaction?.request.regions[0].rect.x += 1
            try await self.refused(request, files: files, client: client, code: .verificationFailed)
        }
    }

    func testChangedDPIWithOldReviewRefusesWithoutStageOrPublication() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            var request = try files.apply(review)
            request.redaction?.request.render.dpi = 144
            try await self.refused(request, files: files, client: client, code: .verificationFailed)
        }
    }

    func testChangedMarginWithOldReviewRefusesWithoutStageOrPublication() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            var request = try files.apply(review)
            request.redaction?.request.render.edgeMarginPixels = 3
            try await self.refused(request, files: files, client: client, code: .verificationFailed)
        }
    }

    func testConsentFromAnotherGenuineSignedReviewCannotBeReused() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            var other = try files.prepare()
            other.redaction?.request.regions[0].rect.x += 1
            let otherReply = try await client.execute(other, credential: nil, sources: [files.source], stages: [])
            XCTAssertNil(otherReply.error)
            let otherReview = try XCTUnwrap(otherReply.redactionReview)
            var apply = try files.apply(review); apply.redaction?.consent = try files.consent(otherReview)
            try await self.refused(apply, files: files, client: client, code: .fidelityRequiresReview)
        }
    }

    func testSourceTamperBetweenPrepareAndApplyRefusesAfterRealDescriptorRead() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            try files.mutate(files.input)
            try await self.refused(files.apply(review), files: files, client: client, code: .sourceChanged, sourceUnchanged: false)
        }
    }

    func testForgedDescriptorAndIdentityHashCannotCertifyOriginalBytes() async throws {
        try await withFiles { files, client in
            let old = files.transport.sources[0]
            let forged = String(repeating: "a", count: 64)
            let source = WorkerSourceDescriptor(operationID: old.operationID, sessionID: old.sessionID,
                revision: .init(revisionID: old.revision.revisionID, contentHash: forged),
                identity: .init(resourceIdentifier: old.identity.resourceIdentifier, contentHash: forged), byteCount: old.byteCount)
            let transport = WorkerTransportRequest(schemaVersion: 1, operation: files.transport.operation,
                sources: [source], stage: files.transport.stage)
            var request = FoundationStageRequest(transport: transport, manifest: files.manifest, phase: .redactionPrepare)
            request.redaction = .init(request: try FoundationRedactionWire.expected(for: request, regions: files.regions,
                render: FoundationRedactionWire.render72), review: nil, consent: nil)
            try await self.refused(request, files: files, client: client, code: .sourceChanged)
            XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, 1)
        }
    }

    func testAuthoredEditDenialRefusesBeforeReviewAndStage() async throws {
        let encrypted = try SignedRedactionFiles.protected(access: 16)
        try await withFiles(bytes: encrypted, pages: 1) { files, client in
            try await self.refused(files.prepare(), files: files, client: client, code: .permissionDenied, credential: EphemeralPDFCredential(password: "owner"))
        }
    }

    func testAuthoredCopyDenialRefusesBeforeReviewAndStage() async throws {
        let encrypted = try SignedRedactionFiles.protected(access: 8)
        try await withFiles(bytes: encrypted, pages: 1) { files, client in
            try await self.refused(files.prepare(), files: files, client: client, code: .permissionDenied, credential: EphemeralPDFCredential(password: "owner"))
        }
    }

    func testEncryptedEvenOwnerWithAllPermissionsRefusesBeforeReviewAndStage() async throws {
        let encrypted = try SignedRedactionFiles.protected(access: 255)
        try await withFiles(bytes: encrypted, pages: 1) { files, client in
            try await self.refused(files.prepare(), files: files, client: client, code: .permissionDenied, credential: EphemeralPDFCredential(password: "owner"))
        }
    }

    func testMissingPasswordRefusesBeforeReviewAndStage() async throws {
        let encrypted = try SignedRedactionFiles.protected(access: 255)
        try await withFiles(bytes: encrypted, pages: 1) { files, client in
            try await self.refused(files.prepare(), files: files, client: client, code: .passwordRequired, credential: nil)
        }
    }

    func testWrongPasswordRefusesBeforeReviewAndStage() async throws {
        let encrypted = try SignedRedactionFiles.protected(access: 255)
        try await withFiles(bytes: encrypted, pages: 1) { files, client in
            try await self.refused(files.prepare(), files: files, client: client, code: .authenticationFailed, credential: EphemeralPDFCredential(password: "wrong"))
        }
    }

    func testCertificateSignatureRefusesBeforeReviewAndStage() async throws {
        try await withFiles(bytes: SignedRedactionFiles.simplePDF(signature: true, certified: false), pages: 1) { files, client in
            try await self.refused(files.prepare(), files: files, client: client, code: .fidelityRequiresReview)
        }
    }

    func testCertificationSignatureRefusesBeforeReviewAndStage() async throws {
        try await withFiles(bytes: SignedRedactionFiles.simplePDF(signature: true, certified: true), pages: 1) { files, client in
            try await self.refused(files.prepare(), files: files, client: client, code: .fidelityRequiresReview)
        }
    }

    func testActualTrailingByteFailsRealRuntimeVerifierBeforeStageWrite() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            client.armFoundationForQualification(.redactionAppendTrailingByte)
            try await self.refused(files.apply(review), files: files, client: client, code: .verificationFailed)
            let observation = try XCTUnwrap(client.lastFoundationObservationForQualification)
            XCTAssertTrue(observation.nativeEntered); XCTAssertTrue(observation.nativeBalanced); XCTAssertFalse(observation.wrote)
        }
    }

    func testActualImageMutationFailsRealRuntimeVerifierBeforeStageWrite() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            client.armFoundationForQualification(.redactionCorruptImage)
            try await self.refused(files.apply(review), files: files, client: client, code: .verificationFailed)
            let observation = try XCTUnwrap(client.lastFoundationObservationForQualification)
            XCTAssertTrue(observation.nativeEntered); XCTAssertTrue(observation.nativeBalanced); XCTAssertFalse(observation.wrote)
        }
    }

    func testActualNativePixelMutationFailsRealRuntimeVerifierBeforeStageWrite() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            client.armFoundationForQualification(.redactionVerifierPixel)
            try await self.refused(files.apply(review), files: files, client: client, code: .verificationFailed)
            let observation = try XCTUnwrap(client.lastFoundationObservationForQualification)
            XCTAssertTrue(observation.nativeEntered); XCTAssertTrue(observation.nativeBalanced); XCTAssertFalse(observation.wrote)
        }
    }

    func testCancelBeforeVerifierWritesNoStageAndDrainsActualHeldJob() async throws {
        try await cancellationAt(.redactionBeforeVerifier, phase: .redactionBeforeVerifierHeld)
    }
    func testCancelAfterVerificationWritesNoStageAndDrainsActualHeldJob() async throws {
        try await cancellationAt(.redactionAfterVerification, phase: .redactionVerifiedHeld)
    }

    func testHeldRealJobRetainsSingleClientAndNativeLaneUntilDrain() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            client.armFoundationForQualification(.redactionBeforeVerifier)
            let request = try files.apply(review), id = files.transport.operation.operationID
            let pending = Task { try await client.execute(request, credential: nil, sources: [files.source], stages: [files.stage]) }
            do {
                let held = try await self.waitFor(client, id: id, phase: .redactionBeforeVerifierHeld)
                XCTAssertEqual(held.activeNativeJobs, 1); XCTAssertNotEqual(held.processID, getpid()); XCTAssertGreaterThan(held.processID, 0)
                XCTAssertEqual(held.watchdogKind, .standard); XCTAssertFalse(client.foundationDrained)
                do {
                    _ = try await client.execute(files.prepare(), credential: nil, sources: [files.source], stages: [])
                    XCTFail("A second client request entered before real drain")
                } catch let error as OperationError { XCTAssertEqual(error.code, .resourceLimit) }
                _ = try await client.controlFoundationForQualification(id, action: "release")
                let reply = try await pending.value
                XCTAssertNil(reply.error); XCTAssertNotNil(reply.stage)
                self.assertDrained(client, operationID: id, handles: 2, wrote: true)
            } catch {
                _ = try? await client.controlFoundationForQualification(id, action: "release")
                _ = try? await pending.value
                throw error
            }
        }
    }

    func testUnresponsiveExistingJobUsesExistingWatchdogAndExplicitRecovery() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            client.armFoundationForQualification(.redactionUnresponsive)
            let request = try files.apply(review), id = files.transport.operation.operationID
            let pending = Task { try await client.execute(request, credential: nil, sources: [files.source], stages: [files.stage]) }
            do {
                let held = try await self.waitFor(client, id: id, phase: .redactionBeforeVerifierHeld)
                XCTAssertEqual(held.watchdogKind, .standard); XCTAssertFalse(client.foundationDrained)
                _ = try? await client.controlFoundationForQualification(id, action: "expire-watchdog")
                do { _ = try await pending.value; XCTFail("Unresponsive real helper returned success") }
                catch let error as OperationError { XCTAssertEqual(error.code, .workerCrashed) }
                var dead = false
                for _ in 0..<100 {
                    errno = 0
                    if kill(held.processID, 0) == -1 && errno == ESRCH { dead = true; break }
                    try await Task.sleep(for: .milliseconds(25))
                }
                XCTAssertTrue(dead); XCTAssertFalse(client.foundationDrained)
                let submitted = try client.qualificationSnapshot().submittedJobs
                // launchd may delay restarting a just-killed XPC service. An explicit
                // recovery attempt may refuse until the signed receiver is available.
                // No work is retried here: each attempt is the same control-only RPC.
                let recoveryDeadline = ContinuousClock.now + .seconds(20)
                while true {
                    do {
                        try await client.recover()
                        break
                    } catch let error as OperationError where error.code == .recoveryRequired {
                        XCTAssertFalse(client.foundationDrained)
                        XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, submitted)
                        let stageDuringRecovery = try await files.stageBytes()
                        XCTAssertEqual(stageDuringRecovery, Data())
                        XCTAssertFalse(FileManager.default.fileExists(atPath: files.destination.path))
                        guard ContinuousClock.now < recoveryDeadline else { throw error }
                        try await Task.sleep(for: .milliseconds(500))
                    }
                }
                XCTAssertTrue(client.foundationDrained)
                XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, submitted)
                do {
                    _ = try await client.execute(request, credential: nil, sources: [files.source], stages: [files.stage])
                    XCTFail("Pre-recovery operation replayed")
                } catch let error as OperationError { XCTAssertEqual(error.code, .recoveryRequired) }
                let readback5 = try await files.stageBytes()
                XCTAssertEqual(readback5, Data())
                XCTAssertFalse(FileManager.default.fileExists(atPath: files.destination.path))
            } catch {
                // This DEBUG hold deliberately ignores release/cancel; expire only
                // its existing watchdog, then await the real transfer before teardown.
                _ = try? await client.controlFoundationForQualification(id, action: "expire-watchdog")
                _ = try? await pending.value
                throw error
            }
        }
    }

    func testHostActualStageReadbackMismatchCreatesNoArtifactOrPublication() async throws {
        try await self.hostAttack("stage")
    }

    func testHostActualSourceReadbackMismatchCreatesNoArtifactOrPublication() async throws {
        try await self.hostAttack("source")
    }

    func testHostForgedReceiptHashCreatesNoArtifactOrPublication() async throws {
        try await self.hostAttack("hash")
    }

    func testHostForgedReceiptByteCountCreatesNoArtifactOrPublication() async throws {
        try await self.hostAttack("count")
    }

    func testHostForgedVerifierBindingCreatesNoArtifactOrPublication() async throws {
        try await self.hostAttack("binding")
    }

    func testHostForgedVerifierPixelsCreatesNoArtifactOrPublication() async throws {
        try await self.hostAttack("pixels")
    }

    func testHostMissingCleanupCreatesNoArtifactOrPublication() async throws {
        try await self.hostAttack("cleanup")
    }

    func testHostMatchingReceiptCannotHideTrailingPayload() async throws {
        try await self.hostAttack("matching-extra")
    }

    func testHostMatchingReceiptCannotHideGeometryChange() async throws {
        try await self.hostAttack("matching-geometry")
    }

    func testHostMatchingReceiptCannotHideImagePixelChange() async throws {
        try await self.hostAttack("matching-image")
    }

    func testCurrentRevisionChangesDuringLossReviewRefuseBeforeApplyAndArtifact() async throws {
        try await withFiles { files, client in
            let (store, base) = try await files.importedStore()
            var changed = false
            do {
                _ = try await FoundationStageCoordinator(client: client).prepareRedactionForQualification(
                    store: store, sessionID: files.transport.operation.sessionID, expectedBase: base.revisionID,
                    regions: files.regions, privateStageURL: files.hostStage) { review in
                        _ = try await files.advance(store: store, base: base); changed = true
                        return try files.consent(review)
                    }
                XCTFail("Stale reviewed revision produced an artifact")
            } catch let error as OperationError { XCTAssertEqual(error.code, .revisionConflict) }
            XCTAssertTrue(changed, "The real review callback must run before this stale-state assertion")
            XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, 1)
            XCTAssertFalse(FileManager.default.fileExists(atPath: files.hostStage.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: files.destination.path))
        }
    }

    func testStaleExpectedBaseRefusesBeforeWorkerDispatchOrStageCreation() async throws {
        try await withFiles { files, client in
            let (store, _) = try await files.importedStore()
            do {
                _ = try await FoundationStageCoordinator(client: client).prepareRedactionForQualification(
                    store: store, sessionID: files.transport.operation.sessionID, expectedBase: RevisionID(rawValue: UUID()),
                    regions: files.regions, privateStageURL: files.hostStage) { _ in XCTFail("Stale revision asked consent"); return nil }
                XCTFail("Stale expected base admitted")
            } catch let error as OperationError { XCTAssertEqual(error.code, .revisionConflict) }
            XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, 0)
            XCTAssertFalse(FileManager.default.fileExists(atPath: files.hostStage.path))
        }
    }

    func testRefusedLossReviewNeverDispatchesApplyOrPublishes() async throws {
        try await withFiles { files, client in
            let (store, base) = try await files.importedStore(); var reviewed = false
            do {
                _ = try await FoundationStageCoordinator(client: client).prepareRedactionForQualification(
                    store: store, sessionID: files.transport.operation.sessionID, expectedBase: base.revisionID,
                    regions: files.regions, privateStageURL: files.hostStage) { _ in reviewed = true; return nil }
                XCTFail("Refused loss review produced candidate")
            } catch let error as OperationError { XCTAssertEqual(error.code, .fidelityRequiresReview) }
            XCTAssertTrue(reviewed); XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, 1)
            XCTAssertFalse(FileManager.default.fileExists(atPath: files.hostStage.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: files.destination.path))
        }
    }

    func testSelectedSourceDestinationCollisionRefusesActualNewCopyPublication() async throws {
        try await self.publicationAttack("source")
    }

    func testExistingDestinationCollisionRefusesActualNewCopyPublication() async throws {
        try await self.publicationAttack("existing")
    }

    func testSourceHardlinkDestinationCollisionRefusesActualNewCopyPublication() async throws {
        try await self.publicationAttack("hardlink")
    }

    func testSourceSymlinkDestinationCollisionRefusesActualNewCopyPublication() async throws {
        try await self.publicationAttack("symlink")
    }

    func testChangedSourceAtPublicationRefusesActualNewCopyPublication() async throws {
        try await self.publicationAttack("tamper")
    }

    func testArtifactReadbackMismatchAtPublicationRefusesActualNewCopyPublication() async throws {
        try await self.publicationAttack("artifact")
    }

    func testLegacyFoundationEncodingOmitsQualificationKeysExactlyWhenNil() async throws {
        try await withFiles { files, _ in
            let ordinary = files.request(.roundTrip)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(ordinary)) as? [String: Any])
            XCTAssertEqual(Set(object.keys), Set(["schemaVersion", "transport", "manifest", "phase"]))
            XCTAssertNil(object["redaction"])
            let reply = FoundationStageReply(operationID: files.transport.operation.operationID,
                sessionID: files.transport.operation.sessionID, revision: files.transport.sources[0].revision,
                stageID: files.transport.stage.stageID, inspection: nil, stage: nil,
                error: OperationError(code: .providerUnavailable), cleanup: nil)
            let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(reply)) as? [String: Any])
            XCTAssertNil(encoded["redactionReview"]); XCTAssertNil(encoded["redactionVerification"])
            XCTAssertEqual(encoded["schemaVersion"] as? Int, 2)
        }
    }

    func testUnknownAndNullRequestKeysAtEveryTypedNestingAreRejected() async throws {
        try await withFiles { files, _ in
            let bytes = try JSONEncoder().encode(files.prepare())
            for path in [[], ["redaction"], ["redaction", "request"], ["redaction", "request", "binding"],
                         ["redaction", "request", "render"], ["redaction", "request", "render", "fill"],
                         ["redaction", "request", "regions", "0"], ["redaction", "request", "regions", "0", "rect"]] {
                for (key, value) in [("unexpected", NSNumber(value: 1) as Any), ("unexpected", NSNull() as Any)] {
                    let malformed = try self.rewrite(bytes, path: path) { $0[key] = value }
                    XCTAssertThrowsError(try WorkerTransportCodec.decode(FoundationStageRequest.self, malformed), "\(path)")
                }
            }
            let malformed = try self.rewrite(bytes, path: []) { $0["redaction"] = NSNull() }
            XCTAssertThrowsError(try WorkerTransportCodec.decode(FoundationStageRequest.self, malformed))
        }
    }

    func testUnknownNullAndMissingReviewConsentReceiptKeysAreRejected() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            let bytes = try JSONEncoder().encode(files.apply(review))
            for path in [["redaction", "review"], ["redaction", "consent"], ["redaction", "review", "geometry", "0"],
                         ["redaction", "review", "pages", "0"], ["redaction", "review", "pages", "0", "masks", "0"]] {
                let unknown = try self.rewrite(bytes, path: path) { $0["unrecognized"] = 1 }
                XCTAssertThrowsError(try WorkerTransportCodec.decode(FoundationStageRequest.self, unknown))
            }
            for key in ["review", "consent"] {
                let null = try self.rewrite(bytes, path: ["redaction"]) { $0[key] = NSNull() }
                XCTAssertThrowsError(try WorkerTransportCodec.decode(FoundationStageRequest.self, null))
            }
            let reply = try await client.execute(files.apply(review), credential: nil, sources: [files.source], stages: [files.stage])
            XCTAssertNil(reply.error); _ = try XCTUnwrap(reply.redactionVerification)
            let encoded = try JSONEncoder().encode(reply)
            for path in [["redactionVerification"], ["redactionVerification", "binding"], ["redactionVerification", "pages", "0"]] {
                let unknown = try self.rewrite(encoded, path: path) { $0["unexpected"] = 1 }
                XCTAssertThrowsError(try FoundationStageReply.decode(unknown, for: files.apply(review)))
            }
            let missing = try self.rewrite(encoded, path: []) { $0.removeValue(forKey: "redactionVerification") }
            XCTAssertThrowsError(try FoundationStageReply.decode(missing, for: files.apply(review)))
        }
    }

    func testWireUnknownPhaseIsRejected() async throws {
        try await withFiles { files, _ in
            let bytes = try JSONEncoder().encode(files.prepare())
            let malformed = try self.rewrite(bytes, path: []) { object in object["phase"] = "redact.apply" }
            XCTAssertThrowsError(try WorkerTransportCodec.decode(FoundationStageRequest.self, malformed))
        }
    }

    func testWireBooleanApprovalInsteadOfConsentIsRejected() async throws {
        try await withFiles { files, _ in
            let bytes = try JSONEncoder().encode(files.prepare())
            let malformed = try self.rewrite(bytes, path: []) { object in object["redaction"] = ["approved": true] }
            XCTAssertThrowsError(try WorkerTransportCodec.decode(FoundationStageRequest.self, malformed))
        }
    }

    func testWireNullRequiredPhaseIsRejected() async throws {
        try await withFiles { files, _ in
            let bytes = try JSONEncoder().encode(files.prepare())
            let malformed = try self.rewrite(bytes, path: []) { object in object["phase"] = NSNull() }
            XCTAssertThrowsError(try WorkerTransportCodec.decode(FoundationStageRequest.self, malformed))
        }
    }

    func testWireUnknownSchemaIsRejected() async throws {
        try await withFiles { files, _ in
            let bytes = try JSONEncoder().encode(files.prepare())
            let malformed = try self.rewrite(bytes, path: []) { object in object["schemaVersion"] = 3 }
            XCTAssertThrowsError(try WorkerTransportCodec.decode(FoundationStageRequest.self, malformed))
        }
    }

    func testWireCountHashAndFiniteCoordinateLimitsRejectBeforeDispatch() async throws {
        try await withFiles { files, client in
            var request = try files.prepare()
            request.redaction?.request.binding.baseSHA256 = Data(repeating: 0, count: 31)
            XCTAssertThrowsError(try request.validate())
            request = try files.prepare(); request.redaction?.request.pageIDs = Array(repeating: UUID(), count: 9)
            XCTAssertThrowsError(try request.validate())
            request = try files.prepare(); request.redaction?.request.regions = Array(repeating: files.regions[0], count: 257)
            XCTAssertThrowsError(try request.validate())
            request = try files.prepare(); request.redaction?.request.regions[0].rect.x = .infinity
            XCTAssertThrowsError(try request.validate())
            request = try files.prepare(); request.redaction?.request.render.dpi = 96
            XCTAssertThrowsError(try request.validate())
            XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, 0)
        }
    }

    func testCompleteWireCeilingRemainsOneMiBIncludingBase64Review() async throws {
        XCTAssertEqual(WorkerTransportCodec.maximumWireBytes, 1_048_576)
        let oversized = Data(repeating: 32, count: WorkerTransportCodec.maximumWireBytes + 1)
        XCTAssertThrowsError(try WorkerTransportCodec.decode(FoundationStageRequest.self, oversized))
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            var request = try files.apply(review)
            request.redaction?.review?.pages[0].sanitizedPNG = Data(repeating: 1, count: FoundationRedactionWire.maximumPNGBytes + 1)
            XCTAssertThrowsError(try request.validate())
            XCTAssertThrowsError(try FoundationRedactionWire.bounded(request))
        }
    }

    func testPrepareWithStageDescriptorAndApplyWithoutStageRejectDescriptorShape() async throws {
        try await withFiles { files, client in
            do {
                _ = try await client.execute(files.prepare(), credential: nil, sources: [files.source], stages: [files.stage])
                XCTFail("Prepare admitted an output capability")
            } catch let error as OperationError { XCTAssertEqual(error.code, .verificationFailed) }
            let review = try await self.prepare(files, client)
            do {
                _ = try await client.execute(files.apply(review), credential: nil, sources: [files.source], stages: [])
                XCTFail("Apply omitted private-stage capability")
            } catch let error as OperationError { XCTAssertEqual(error.code, .verificationFailed) }
        }
    }

    func testSourceAndPrivateStageIdentityCollisionRefusesBeforeWrite() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            let stage = WorkerStageDescriptor(stageID: UUID(), resourceIdentifier: files.transport.sources[0].identity.resourceIdentifier,
                byteLimit: WorkerTransportCodec.maximumStageBytes)
            let transport = WorkerTransportRequest(schemaVersion: 1, operation: files.transport.operation,
                sources: files.transport.sources, stage: stage)
            var apply = FoundationStageRequest(transport: transport, manifest: files.manifest, phase: .redactionApply)
            apply.redaction = try files.apply(review).redaction
            let reply = try await client.execute(apply, credential: nil, sources: [files.source], stages: [files.source])
            XCTAssertEqual(reply.error?.code, .nameCollision); XCTAssertNil(reply.stage)
            let readback6 = try await files.sourceBytes()
            XCTAssertEqual(readback6, files.bytes)
            XCTAssertTrue(client.foundationDrained)
        }
    }

    func testCurrentRevisionChangesWhileActualVerifiedJobIsHeldPreventHostArtifact() async throws {
        try await withFiles { files, client in
            let (store, base) = try await files.importedStore()
            var applyID: UUID?
            let pending = Task { try await FoundationStageCoordinator(client: client).prepareRedactionForQualification(
                store: store, sessionID: files.transport.operation.sessionID, expectedBase: base.revisionID,
                regions: files.regions, privateStageURL: files.hostStage) { review in
                    applyID = review.request.binding.operationID
                    client.armFoundationForQualification(.redactionAfterVerification)
                    return try files.consent(review)
                } }
            do {
                for _ in 0..<240 {
                    if applyID != nil { break }
                    try await Task.sleep(for: .milliseconds(20))
                }
                let id = try XCTUnwrap(applyID)
                _ = try await self.waitFor(client, id: id, phase: .redactionVerifiedHeld)
                _ = try await files.advance(store: store, base: base)
                _ = try await client.controlFoundationForQualification(id, action: "release")
                do { _ = try await pending.value; XCTFail("Stale result became host artifact") }
                catch let error as OperationError { XCTAssertEqual(error.code, .revisionConflict) }
                XCTAssertFalse(FileManager.default.fileExists(atPath: files.hostStage.path))
                XCTAssertFalse(FileManager.default.fileExists(atPath: files.destination.path))
            } catch {
                if let id = applyID { _ = try? await client.controlFoundationForQualification(id, action: "release") }
                _ = try? await pending.value
                throw error
            }
        }
    }

    func testSourceTamperWhileActualVerifiedWorkerIsHeldRefusesBeforeStage() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            client.armFoundationForQualification(.redactionAfterVerification)
            let request = try files.apply(review), id = files.transport.operation.operationID
            let pending = Task { try await client.execute(request, credential: nil, sources: [files.source], stages: [files.stage]) }
            do {
                _ = try await self.waitFor(client, id: id, phase: .redactionVerifiedHeld)
                try files.mutate(files.input)
                _ = try await client.controlFoundationForQualification(id, action: "release")
                let reply = try await pending.value
                XCTAssertEqual(reply.error?.code, .sourceChanged); XCTAssertNil(reply.stage)
                self.assertDrained(client, operationID: id, handles: 2, wrote: false)
                let actual = try await files.stageBytes(); XCTAssertTrue(actual.isEmpty)
                XCTAssertFalse(FileManager.default.fileExists(atPath: files.destination.path))
            } catch {
                _ = try? await client.controlFoundationForQualification(id, action: "release")
                _ = try? await pending.value; throw error
            }
        }
    }

    func testCancelAfterActualWriteRollsBackExistingPrivateStageAndDrains() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            client.armFoundationForQualification(.afterWrite)
            let request = try files.apply(review), id = files.transport.operation.operationID
            let pending = Task { try await client.execute(request, credential: nil, sources: [files.source], stages: [files.stage]) }
            do {
                let held = try await self.waitFor(client, id: id, phase: .writeHeld)
                XCTAssertTrue(held.wrote); XCTAssertEqual(held.activeNativeJobs, 1)
                let produced = try await files.stageBytes(); XCTAssertFalse(produced.isEmpty)
                _ = try await client.controlFoundationForQualification(id, action: "cancel")
                let reply = try await pending.value
                XCTAssertEqual(reply.error?.code, .cancelled); XCTAssertNil(reply.stage)
                self.assertDrained(client, operationID: id, handles: 2, wrote: true)
                XCTAssertEqual(client.lastFoundationObservationForQualification?.rollbackAttempts, 1)
                let actual = try await files.stageBytes(); XCTAssertTrue(actual.isEmpty)
                let original = try await files.sourceBytes(); XCTAssertEqual(original, files.bytes)
                XCTAssertFalse(FileManager.default.fileExists(atPath: files.destination.path))
            } catch {
                _ = try? await client.controlFoundationForQualification(id, action: "release")
                _ = try? await pending.value; throw error
            }
        }
    }

    func testTypedRedactionPayloadCannotBypassOrdinaryPhaseGrammar() async throws {
        try await withFiles { files, _ in
            var ordinary = files.request(.roundTrip)
            ordinary.redaction = try files.prepare().redaction
            XCTAssertThrowsError(try ordinary.validate())
        }
    }

    func testNonpositiveStageReceiptAndVerifierCountsCannotAdmitSuccess() async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client), request = try files.apply(review)
            let reply = try await client.execute(request, credential: nil, sources: [files.source], stages: [files.stage])
            XCTAssertNil(reply.error); _ = try XCTUnwrap(reply.stage)
            for count in [0, -1] {
                let encoded = try JSONEncoder().encode(reply)
                let changed = try self.rewrite(encoded, path: ["stage"]) { $0["byteCount"] = count }
                let malformed = try self.rewrite(changed, path: ["redactionVerification"]) {
                    $0["byteCount"] = count; $0["accountedByteCount"] = count
                }
                XCTAssertThrowsError(try FoundationStageReply.decode(malformed, for: request))
            }
        }
    }

    private func prepare(_ files: SignedRedactionFiles, _ client: DocumentWorkerClient) async throws -> FoundationRedactionReview {
        let request = try files.prepare()
        let reply = try await client.execute(request, credential: nil, sources: [files.source], stages: [])
        XCTAssertNil(reply.error, "Positive prepare must execute in the real signed worker; providerUnqualified is a RED behavioral failure")
        let review = try XCTUnwrap(reply.redactionReview)
        try reply.validate(for: request); try review.validate()
        XCTAssertEqual(review.request, try files.independent()); XCTAssertNil(reply.stage); XCTAssertNil(reply.redactionVerification)
        let readback7 = try await files.stageBytes()
        XCTAssertEqual(readback7, Data())
        let readback8 = try await files.sourceBytes()
        XCTAssertEqual(readback8, files.bytes)
        assertDrained(client, operationID: files.transport.operation.operationID, handles: 1, wrote: false)
        return review
    }
    private func assertDrained(_ client: DocumentWorkerClient, operationID: UUID, handles: Int, wrote: Bool,
                               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(client.foundationDrained, file: file, line: line)
        guard let observed = client.lastFoundationObservationForQualification else {
            XCTFail("Missing actual signed-channel process observation", file: file, line: line); return
        }
        XCTAssertEqual(observed.operationID, operationID, file: file, line: line)
        XCTAssertGreaterThan(observed.processID, 0, file: file, line: line)
        XCTAssertNotEqual(observed.processID, getpid(), file: file, line: line)
        // DocumentWorkerClient validates this PID against NSXPCConnection.processIdentifier;
        // the worker cannot bind itself by returning its own claimed PID alone.
        XCTAssertTrue(observed.nativeEntered, file: file, line: line)
        XCTAssertTrue(observed.nativeBalanced, file: file, line: line)
        XCTAssertEqual(observed.wrote, wrote, file: file, line: line)
        XCTAssertTrue(observed.cleanupComplete, file: file, line: line)
        XCTAssertEqual(observed.activeNativeJobs, 0, file: file, line: line)
        XCTAssertEqual(observed.closedHandles, handles, file: file, line: line)
        XCTAssertEqual(observed.closePasses, 1, file: file, line: line)
        XCTAssertEqual(observed.phase, .finished, file: file, line: line)
        if let snapshot = try? client.qualificationSnapshot() {
            XCTAssertEqual(snapshot.ownedHandleCount, 0, file: file, line: line)
            XCTAssertEqual(snapshot.activeConnectionCount, 0, file: file, line: line)
            XCTAssertEqual(snapshot.duplicatedHandleCount, snapshot.closedHandleCount, file: file, line: line)
            XCTAssertEqual(snapshot.closeFailureCount, 0, file: file, line: line)
        } else { XCTFail("Missing host duplicate-owner snapshot", file: file, line: line) }
    }
    private func refused(_ request: FoundationStageRequest, files: SignedRedactionFiles, client: DocumentWorkerClient,
                         code: OperationErrorCode, credential: EphemeralPDFCredential? = nil,
                         sourceUnchanged: Bool = true) async throws {
        let before = try client.qualificationSnapshot().submittedJobs
        var wireAdmitted = false
        do { try request.validate(); wireAdmitted = true } catch {}
        do {
            let reply = try await client.execute(request, credential: credential, sources: [files.source],
                stages: request.phase.requiresStage ? [files.stage] : [])
            XCTAssertEqual(reply.error?.code, code)
            XCTAssertNil(reply.stage); XCTAssertNil(reply.redactionReview); XCTAssertNil(reply.redactionVerification)
            XCTAssertNotNil(reply.cleanup)
        } catch let error as OperationError { XCTAssertEqual(error.code, code) }
        if wireAdmitted { XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, before + 1) }
        XCTAssertTrue(client.foundationDrained)
        let readback9 = try await files.stageBytes()
        XCTAssertEqual(readback9, Data())
        let readback10 = try await files.sourceBytes()
        if sourceUnchanged { XCTAssertEqual(readback10, files.bytes) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.destination.path))
    }
    private func waitFor(_ client: DocumentWorkerClient, id: UUID, phase: FoundationQualificationPhase) async throws -> FoundationQualificationObservation {
        for _ in 0..<240 {
            do {
                if let observed = try await client.controlFoundationForQualification(id, action: "observe"), observed.phase == phase {
                    XCTAssertGreaterThan(observed.processID, 0); XCTAssertNotEqual(observed.processID, getpid())
                    return observed
                }
            } catch let error as OperationError { if error.code != .resourceLimit { throw error } }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Real signed job never reached the requested native checkpoint")
        throw OperationError(code: .verificationFailed)
    }
    private func cancellationAt(_ mode: FoundationQualificationMode, phase: FoundationQualificationPhase) async throws {
        try await withFiles { files, client in
            let review = try await self.prepare(files, client)
            client.armFoundationForQualification(mode)
            let request = try files.apply(review), id = files.transport.operation.operationID
            let pending = Task { try await client.execute(request, credential: nil, sources: [files.source], stages: [files.stage]) }
            do {
                let held = try await self.waitFor(client, id: id, phase: phase)
                XCTAssertEqual(held.activeNativeJobs, 1); XCTAssertFalse(held.wrote); XCTAssertFalse(client.foundationDrained)
                // Cooperatively cancel THIS real job; the existing watchdog stays armed.
                _ = try await client.controlFoundationForQualification(id, action: "cancel")
                let reply = try await pending.value
                XCTAssertEqual(reply.error?.code, .cancelled); XCTAssertNil(reply.stage)
                self.assertDrained(client, operationID: id, handles: 2, wrote: false)
                let readback11 = try await files.stageBytes()
                XCTAssertEqual(readback11, Data())
                XCTAssertFalse(FileManager.default.fileExists(atPath: files.destination.path))
            } catch {
                _ = try? await client.controlFoundationForQualification(id, action: "release")
                _ = try? await pending.value
                throw error
            }
        }
    }
    private func hostAttack(_ kind: String) async throws {
        try await withFiles { files, client in
            let (store, base) = try await files.importedStore()
            var attacked = false
            @MainActor func attack(_ bytes: Data) throws -> Data {
                let object = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
                guard object["stage"] != nil else {
                    client.alterNextFoundationReplyForQualification(attack); return bytes
                }
                attacked = true
                if kind == "stage" { try files.mutate(files.hostStage); return bytes }
                if kind == "source" { try files.mutate(files.workspace.appendingPathComponent(base.privateRelativePath.rawValue)); return bytes }
                if kind == "cleanup" { return try self.rewrite(bytes, path: []) { $0.removeValue(forKey: "cleanup") } }
                if kind.hasPrefix("matching-") {
                    var actual = try Data(contentsOf: files.hostStage)
                    if kind == "matching-extra" { actual.append(Data("HIDDEN_UNACCOUNTED_PAYLOAD".utf8)) }
                    if kind == "matching-geometry" {
                        let needle = Data("[0 0 128 128]".utf8)
                        let span = try XCTUnwrap(actual.range(of: needle))
                        actual.replaceSubrange(span, with: Data("[0 0 127 128]".utf8))
                    }
                    if kind == "matching-image" {
                        let image = try XCTUnwrap(actual.range(of: Data("/Subtype /Image".utf8)))
                        let stream = try XCTUnwrap(actual.range(of: Data("stream\n".utf8), in: image.upperBound..<actual.endIndex))
                        actual[stream.upperBound] ^= 1
                    }
                    // Mutate the REAL produced stage and match every shallow hash/length
                    // claim. Only independent actual-byte inventory/pixel checks can refuse.
                    let handle = try FileHandle(forUpdating: files.hostStage)
                    do { try handle.truncate(atOffset: 0); try handle.write(contentsOf: actual); try handle.synchronize(); try handle.close() }
                    catch { try? handle.close(); throw error }
                    let changedStage = try self.rewrite(bytes, path: ["stage"]) {
                        $0["contentHash"] = SignedRedactionFiles.hash(actual); $0["byteCount"] = actual.count
                    }
                    return try self.rewrite(changedStage, path: ["redactionVerification"]) {
                        $0["pdfSHA256"] = Data(SHA256.hash(data: actual)).base64EncodedString()
                        $0["byteCount"] = actual.count; $0["accountedByteCount"] = actual.count
                    }
                }
                let path = ["hash", "count"].contains(kind) ? ["stage"] : kind == "binding" ? ["redactionVerification", "binding"] : ["redactionVerification", "pages", "0"]
                return try self.rewrite(bytes, path: path) { value in
                    if kind == "hash" { value["contentHash"] = String(repeating: "0", count: 64) }
                    if kind == "count" { value["byteCount"] = (value["byteCount"] as? Int ?? 0) + 1 }
                    if kind == "binding" { value["operationID"] = UUID().uuidString }
                    if kind == "pixels" { value["decodedPixelSHA256"] = Data(repeating: 0, count: 32).base64EncodedString() }
                }
            }
            client.alterNextFoundationReplyForQualification(attack)
            do {
                _ = try await FoundationStageCoordinator(client: client).prepareRedactionForQualification(
                    store: store, sessionID: files.transport.operation.sessionID, expectedBase: base.revisionID,
                    regions: files.regions, privateStageURL: files.hostStage) { try files.consent($0) }
                XCTFail("Actual readback/receipt mismatch produced an artifact")
            } catch let error as OperationError { XCTAssertEqual(error.code, .verificationFailed) }
            XCTAssertTrue(attacked, "This case must reach the actual worker output before it can qualify the host gate")
            XCTAssertFalse(FileManager.default.fileExists(atPath: files.hostStage.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: files.destination.path))
            let owners = try client.qualificationSnapshot(); XCTAssertEqual(owners.ownedHandleCount, 0)
            XCTAssertEqual(owners.closedHandleCount, owners.duplicatedHandleCount)
            let readback12 = try await files.sourceBytes()
            if kind != "source" { XCTAssertEqual(readback12, files.bytes) }
        }
    }
    private func publicationAttack(_ kind: String) async throws {
        try await withFiles { files, client in
            let (store, base) = try await files.importedStore()
            let candidate = try await FoundationStageCoordinator(client: client).prepareRedactionForQualification(
                store: store, sessionID: files.transport.operation.sessionID, expectedBase: base.revisionID,
                regions: files.regions, privateStageURL: files.hostStage) { try files.consent($0) }
            let artifactBytes = try Data(contentsOf: candidate.artifact.url)
            var destination = files.destination
            let sentinel = Data("existing destination must survive".utf8)
            if kind == "source" { destination = files.input }
            if kind == "existing" { try sentinel.write(to: destination) }
            if kind == "hardlink" { XCTAssertEqual(link(files.input.path, destination.path), 0) }
            if kind == "symlink" { XCTAssertEqual(symlink(files.input.path, destination.path), 0) }
            let selectedSource = FileAccessSelection(id: UUID(), selectedURL: files.input, role: .sourceRead)
            let fingerprint = try await FileGrantStore().readSnapshot(for: selectedSource, operationID: UUID())
            if kind == "tamper" { try files.mutate(files.input) }
            if kind == "artifact" { try files.mutate(candidate.artifact.url) }
            let publisher = OutputPublisher(grants: FileGrantStore(), privateWorkspaceURL: files.root,
                ioObserver: FileAccessNoopIOObserver(), diagnostics: SignedRedactionDiagnostics())
            do {
                _ = try await ExportCoordinator(publisher: publisher).publish(.init(transactionID: UUID(), source: selectedSource,
                    expectedSource: fingerprint.fingerprint,
                    destination: .init(id: UUID(), selectedURL: destination, role: .outputWrite), artifact: candidate.artifact, intent: .newCopy))
                XCTFail("Unsafe actual new-copy publication succeeded")
            } catch let error as OperationError {
                XCTAssertEqual(error.code, kind == "tamper" ? .sourceChanged : kind == "artifact" ? .verificationFailed : .nameCollision)
            }
            if kind == "existing" { XCTAssertEqual(try Data(contentsOf: destination), sentinel) }
            if ["tamper", "artifact"].contains(kind) { XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path)) }
            let readback13 = try await files.sourceBytes()
            if kind != "tamper" { XCTAssertEqual(readback13, files.bytes) }
            if kind != "artifact" { XCTAssertEqual(try Data(contentsOf: candidate.artifact.url), artifactBytes) }
        }
    }
    private func rewrite(_ bytes: Data, path: [String], change: (inout [String: Any]) -> Void) throws -> Data {
        func visit(_ value: Any, _ path: ArraySlice<String>) throws -> Any {
            guard let key = path.first else {
                var object = try XCTUnwrap(value as? [String: Any]); change(&object); return object
            }
            if var array = value as? [Any], let index = Int(key), array.indices.contains(index) {
                array[index] = try visit(array[index], path.dropFirst()); return array
            }
            var object = try XCTUnwrap(value as? [String: Any])
            object[key] = try visit(try XCTUnwrap(object[key]), path.dropFirst()); return object
        }
        return try JSONSerialization.data(withJSONObject: visit(JSONSerialization.jsonObject(with: bytes), path[...]), options: [.sortedKeys])
    }
    private func imageOnlyAudit(_ bytes: Data, review: FoundationRedactionReview) throws {
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData)), document = try XCTUnwrap(CGPDFDocument(provider))
        let platform = try XCTUnwrap(PDFDocument(data: bytes))
        XCTAssertEqual(document.numberOfPages, review.pages.count); XCTAssertEqual(platform.pageCount, review.pages.count)
        XCTAssertFalse(platform.isEncrypted)
        for (index, expected) in review.pages.enumerated() {
            let page = try XCTUnwrap(document.page(at: index + 1)), dictionary = try XCTUnwrap(page.dictionary)
            XCTAssertEqual(page.rotationAngle, 0)
            XCTAssertEqual(page.getBoxRect(.mediaBox), CGRect(x: 0, y: 0, width: expected.widthPoints, height: expected.heightPoints))
            XCTAssertEqual(page.getBoxRect(.cropBox), page.getBoxRect(.mediaBox))
            let native = try XCTUnwrap(platform.page(at: index))
            XCTAssertTrue((native.string ?? "").isEmpty); XCTAssertTrue(native.annotations.isEmpty)
            var resources: CGPDFDictionaryRef?, images: CGPDFDictionaryRef?, stream: CGPDFStreamRef?
            XCTAssertTrue(CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources))
            let resource = try XCTUnwrap(resources); XCTAssertEqual(CGPDFDictionaryGetCount(resource), 1)
            XCTAssertTrue(CGPDFDictionaryGetDictionary(resource, "XObject", &images))
            let image = try XCTUnwrap(images); XCTAssertEqual(CGPDFDictionaryGetCount(image), 1)
            XCTAssertTrue(CGPDFDictionaryGetStream(image, "Im0", &stream))
            let imageStream = try XCTUnwrap(stream), imageDictionary = try XCTUnwrap(CGPDFStreamGetDictionary(imageStream))
            var width: CGPDFInteger = 0, height: CGPDFInteger = 0
            XCTAssertTrue(CGPDFDictionaryGetInteger(imageDictionary, "Width", &width)); XCTAssertEqual(width, expected.pixelWidth)
            XCTAssertTrue(CGPDFDictionaryGetInteger(imageDictionary, "Height", &height)); XCTAssertEqual(height, expected.pixelHeight)
            var format = CGPDFDataFormat.raw
            let pixels = try XCTUnwrap(CGPDFStreamCopyData(imageStream, &format)) as Data
            XCTAssertEqual(Data(SHA256.hash(data: pixels)), expected.sanitizedPixelSHA256)
        }
    }
    private func raster(_ bytes: Data, index: Int) throws -> (width: Int, height: Int, rgba: [UInt8]) {
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData)), doc = try XCTUnwrap(CGPDFDocument(provider))
        let page = try XCTUnwrap(doc.page(at: index + 1)), crop = page.getBoxRect(.cropBox)
        let rotated = page.rotationAngle % 180 != 0
        let width = Int(rotated ? crop.height : crop.width), height = Int(rotated ? crop.width : crop.height)
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        try rgba.withUnsafeMutableBytes { storage in
            let context = try XCTUnwrap(CGContext(data: storage.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            context.setShouldAntialias(false); context.setAllowsAntialiasing(false); context.interpolationQuality = .none
            context.setFillColor(gray: 1, alpha: 1); context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
            context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)), rotate: 0, preserveAspectRatio: true))
            context.drawPDFPage(page); context.flush()
        }
        return (width, height, rgba)
    }
    private func withFiles(bytes: Data? = nil, pages: Int = 2,
                           body: @MainActor (SignedRedactionFiles, DocumentWorkerClient) async throws -> Void) async throws {
        let files = try SignedRedactionFiles.create(bytes: bytes, pages: pages)
        let client = DocumentWorkerClient()
        do { try await body(files, client) }
        catch {
            if !client.foundationDrained { try? await client.recover() }
            client.close(); try? files.close(); throw error
        }
        if !client.foundationDrained { try? await client.recover() }
        client.close(); try files.close()
    }
}

private nonisolated struct SignedRedactionDiagnostics: OutputPublicationDiagnosticSink {
    func emit(_ value: RedactedDiagnostic) async {}
}

private nonisolated struct SignedRedactionFiles: Sendable {
    let root: URL, source: FileHandle, stage: FileHandle, bytes: Data
    let transport: WorkerTransportRequest, manifest: PageManifest
    var input: URL { root.appendingPathComponent("source.pdf") }
    var destination: URL { root.appendingPathComponent("new-copy.pdf") }
    var hostStage: URL { root.appendingPathComponent("host-stage.pdf") }
    var workspace: URL { root.appendingPathComponent("workspace") }
    var regions: [FoundationRedactionRegion] {
        [.init(pageID: manifest.pageIDs[0].rawValue, rect: .init(x: 4, y: 4, width: 116, height: 112))]
    }
    func request(_ phase: FoundationStagePhase) -> FoundationStageRequest {
        FoundationStageRequest(transport: transport, manifest: manifest, phase: phase)
    }
    func independent() throws -> FoundationRedactionRequest {
        try FoundationRedactionWire.expected(for: request(.inspect), regions: regions, render: FoundationRedactionWire.render72)
    }
    func prepare() throws -> FoundationStageRequest {
        var value = request(.redactionPrepare)
        value.redaction = .init(request: try independent(), review: nil, consent: nil); return value
    }
    func consent(_ review: FoundationRedactionReview) throws -> FoundationRedactionConsent {
        .init(reviewedSHA256: try FoundationRedactionWire.digest(review), acknowledgedLosses: review.losses)
    }
    func forgedConsent(_ review: FoundationRedactionReview) throws -> FoundationRedactionConsent {
        // Deliberately malicious yet exact digest: does NOT turn an altered review into independent authority.
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return .init(reviewedSHA256: Data(SHA256.hash(data: try encoder.encode(review))), acknowledgedLosses: review.losses)
    }
    func apply(_ review: FoundationRedactionReview) throws -> FoundationStageRequest {
        var value = request(.redactionApply)
        value.redaction = .init(request: try independent(), review: review, consent: try consent(review)); return value
    }
    func stageBytes() async throws -> Data { try read(stage) }
    func sourceBytes() async throws -> Data { try read(source) }
    private func read(_ handle: FileHandle) throws -> Data {
        var info = stat(); guard fstat(handle.fileDescriptor, &info) == 0 else { throw OperationError(code: .verificationFailed) }
        guard info.st_size >= 0, info.st_size <= WorkerTransportCodec.maximumStageBytes else { throw OperationError(code: .resourceLimit) }
        var result = Data(count: Int(info.st_size)), offset = 0
        while offset < result.count {
            let count = result.withUnsafeMutableBytes { pread(handle.fileDescriptor, $0.baseAddress!.advanced(by: offset), $0.count - offset, off_t(offset)) }
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw OperationError(code: .verificationFailed) }
            offset += count
        }
        return result
    }
    func mutate(_ url: URL) throws {
        let fd = Darwin.open(url.path, O_WRONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw OperationError(code: .verificationFailed) }
        let byte: [UInt8] = [0]
        let count = byte.withUnsafeBytes { pwrite(fd, $0.baseAddress, 1, 0) }
        let synchronized = fsync(fd), closed = Darwin.close(fd)
        guard count == 1, synchronized == 0, closed == 0 else { throw OperationError(code: .verificationFailed) }
    }
    func close() throws {
        var failed = false
        do { try source.close() } catch { failed = true }
        do { try stage.close() } catch { failed = true }
        do { try FileManager.default.removeItem(at: root) } catch { failed = true }
        if failed { throw OperationError(code: .verificationFailed) }
    }
    static func hash(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
    static func forensicSource() throws -> Data {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let bytes = try Data(contentsOf: root.appendingPathComponent("Tests/Corpus/redaction-independent-t021/source.pdf"))
        guard hash(bytes) == "fd9dcbbca57f79017c65000cd02d523f63c929d46b2522a6d4bed663186da418" else {
            throw OperationError(code: .verificationFailed)
        }
        return bytes
    }
    static func create(bytes: Data?, pages: Int) throws -> Self {
        let bytes: Data = try bytes ?? forensicSource()
        let root = try physicalTestTemporaryDirectory().appendingPathComponent("T021-signed-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var inputFD: Int32 = -1, stageFD: Int32 = -1
        do {
            let input = root.appendingPathComponent("source.pdf"), output = root.appendingPathComponent("private-stage.pdf")
            guard FileManager.default.createFile(atPath: input.path, contents: bytes, attributes: [.posixPermissions: 0o600]) else {
                throw OperationError(code: .verificationFailed)
            }
            inputFD = Darwin.open(input.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
            stageFD = Darwin.open(output.path, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard inputFD >= 0, stageFD >= 0 else { throw OperationError(code: .verificationFailed) }
            func identity(_ fd: Int32) throws -> Data {
                var info = stat(); guard fstat(fd, &info) == 0 else { throw OperationError(code: .verificationFailed) }
                return FoundationStageHostIO.identity(info)
            }
            let manifest = PageManifest(pageIDs: (0..<pages).map { _ in PageID(rawValue: UUID()) })
            let session = SessionID(rawValue: UUID()), base = RevisionID(rawValue: UUID())
            let operation = OperationRequest(operationID: UUID(), sessionID: session, expectedRevisionID: base,
                command: .foundationRoundTrip(regenerating: OrderedPageRange(pageIDs: manifest.pageIDs)), idempotencyKey: UUID())
            let digest = Self.hash(bytes)
            let source = WorkerSourceDescriptor(operationID: operation.operationID, sessionID: session,
                revision: .init(revisionID: base, contentHash: digest), identity: .init(resourceIdentifier: try identity(inputFD), contentHash: digest),
                byteCount: Int64(bytes.count))
            return Self(root: root, source: FileHandle(fileDescriptor: inputFD, closeOnDealloc: false),
                stage: FileHandle(fileDescriptor: stageFD, closeOnDealloc: false), bytes: bytes,
                transport: WorkerTransportRequest(schemaVersion: 1, operation: operation, sources: [source],
                    stage: .init(stageID: UUID(), resourceIdentifier: try identity(stageFD), byteLimit: WorkerTransportCodec.maximumStageBytes)), manifest: manifest)
        } catch {
            if inputFD >= 0 { _ = Darwin.close(inputFD) }; if stageFD >= 0 { _ = Darwin.close(stageFD) }
            try? FileManager.default.removeItem(at: root); throw error
        }
    }
    func importedStore() async throws -> (SessionStore, DocumentRevision) {
        try FileManager.default.createDirectory(at: workspace.appendingPathComponent("incoming"), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let incoming = workspace.appendingPathComponent("incoming/source.pdf")
        guard FileManager.default.createFile(atPath: incoming.path, contents: bytes, attributes: [.posixPermissions: 0o600]) else {
            throw OperationError(code: .verificationFailed)
        }
        let source = transport.sources[0]
        let revision = DocumentRevision(schemaVersion: 1, revisionID: source.revision.revisionID, parentRevisionID: nil,
            contentHash: source.revision.contentHash,
            privateRelativePath: .init(rawValue: "snapshots/" + source.revision.revisionID.rawValue.uuidString.lowercased() + ".pdf"),
            byteCount: source.byteCount, pageManifest: manifest, createdAt: Date(),
            triggeringOperationID: source.operationID, verificationState: .verified)
        let session = DocumentSession(schemaVersion: 1, sessionID: source.sessionID, sourceState: .source, sourceGrantID: UUID(),
            sourceIdentity: source.identity, importedRevisionID: revision.revisionID, currentRevisionID: revision.revisionID,
            savedOutputRevisionID: nil, revisions: [revision], pageIDs: manifest.pageIDs, titleForUI: "T021 synthetic fixture",
            dirty: false, lockState: .unlocked,
            permissionSnapshot: .init(encrypted: false, locked: false, authenticatedRole: .owner,
                canCopy: true, canEdit: true, canAnnotate: true, canFill: true, canSign: true, canPrint: true), recoveryState: .none)
        let store = SessionStore(rootURL: workspace)
        _ = try await store.importSnapshot(session: session, snapshotFile: .init(rawValue: "incoming/source.pdf"))
        return (store, revision)
    }
    func advance(store: SessionStore, base: DocumentRevision) async throws -> DocumentRevision {
        let id = RevisionID(rawValue: UUID()), ingress = PrivateRelativePath(rawValue: "incoming/advanced.pdf")
        let path = workspace.appendingPathComponent(ingress.rawValue)
        guard FileManager.default.createFile(atPath: path.path, contents: bytes, attributes: [.posixPermissions: 0o600]) else {
            throw OperationError(code: .verificationFailed)
        }
        let next = DocumentRevision(schemaVersion: 1, revisionID: id, parentRevisionID: base.revisionID,
            contentHash: base.contentHash, privateRelativePath: .init(rawValue: "snapshots/" + id.rawValue.uuidString.lowercased() + ".pdf"),
            byteCount: base.byteCount, pageManifest: base.pageManifest, createdAt: Date(), triggeringOperationID: UUID(), verificationState: .verified)
        let delta = EditDelta(schemaVersion: 1, baseRevisionID: base.revisionID, newRevisionID: id,
            affectedPageIDs: manifest.pageIDs, affectedResourceIDs: [], undoRevisionID: base.revisionID,
            preservationReport: .init(preserved: [], lost: []), warnings: [])
        _ = try await store.commit(sessionID: transport.operation.sessionID, expectedBase: base.revisionID,
            revision: next, delta: delta, snapshotFile: ingress)
        return next
    }
    func publish(_ artifact: OutputVerifiedFileArtifact) async throws -> OutputPublicationReceipt {
        let selectedSource = FileAccessSelection(id: UUID(), selectedURL: input, role: .sourceRead)
        let fingerprint = try await FileGrantStore().readSnapshot(for: selectedSource, operationID: UUID())
        let publisher = OutputPublisher(grants: FileGrantStore(), privateWorkspaceURL: root,
            ioObserver: FileAccessNoopIOObserver(), diagnostics: SignedRedactionDiagnostics())
        return try await ExportCoordinator(publisher: publisher).publish(.init(transactionID: UUID(), source: selectedSource,
            expectedSource: fingerprint.fingerprint, destination: .init(id: UUID(), selectedURL: destination, role: .outputWrite),
            artifact: artifact, intent: .newCopy))
    }
    static func protected(access: UInt) throws -> Data {
        let doc = try XCTUnwrap(PDFDocument(data: simplePDF()))
        return try XCTUnwrap(doc.dataRepresentation(options: [PDFDocumentWriteOption.userPasswordOption.rawValue: "user",
            PDFDocumentWriteOption.ownerPasswordOption.rawValue: "owner",
            PDFDocumentWriteOption.accessPermissionsOption.rawValue: NSNumber(value: access)]))
    }
    static func simplePDF(signature: Bool = false, certified: Bool = false) -> Data {
        var objects = ["<< /Type /Catalog /Pages 2 0 R" + (signature ? " /AcroForm << /Fields [6 0 R] >>" : "") +
            (certified ? " /Perms << /DocMDP 7 0 R >>" : "") + " >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Resources << >> /Contents 4 0 R >>",
            "<< /Length 0 >>\nstream\n\nendstream", "<< /Title (T021 ordinary control) >>"]
        if signature {
            objects += ["<< /FT /Sig /T (qualification) /V 7 0 R >>",
                "<< /Type /Sig /Filter /Adobe.PPKLite /SubFilter /adbe.pkcs7.detached /ByteRange [0 1 2 1] /Contents <3000>" +
                (certified ? " /Reference [<< /TransformMethod /DocMDP /TransformParams << /P 2 /V /1.2 >> >>]" : "") + " >>"]
        }
        var result = Data("%PDF-1.7\n".utf8), offsets = [0]
        for (index, object) in objects.enumerated() {
            offsets.append(result.count); result.append(Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8))
        }
        let start = result.count
        result.append(Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8))
        for offset in offsets.dropFirst() { result.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        result.append(Data("trailer\n<< /Size \(objects.count + 1) /Root 1 0 R /Info 5 0 R >>\nstartxref\n\(start)\n%%EOF\n".utf8))
        return result
    }
}
#endif