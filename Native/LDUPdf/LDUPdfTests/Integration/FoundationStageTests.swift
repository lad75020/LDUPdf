import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// Source-only T015 regression/composition tests. The production foundation
/// selector produces each stage; DEBUG controls observe/fault its real lifecycle.
/// Parent executes RED before adopting the two proposed defect fixes.
@MainActor final class FoundationStageTests: XCTestCase {
    func testOrphanMalformedAndInconsistentCatalogDocMDPRefuseBeforeRegeneration() async throws {
        for variant in StageTestFiles.CatalogMDP.allCases {
            try await withFiles(bytes: StageTestFiles.catalogMDP(variant)) { files, client in
                let inspected = try await client.execute(files.request(phase: .inspect), credential: nil,
                    sources: [files.source], stages: [])
                XCTAssertNotNil(inspected.error, "Catalog DocMDP ambiguity must fail closed: \(variant)")
                XCTAssertNil(inspected.inspection)
                let rewritten = try await client.execute(files.request(), credential: nil,
                    sources: [files.source], stages: [files.stage])
                XCTAssertNotNil(rewritten.error)
                XCTAssertNil(rewritten.stage)
                let stage = try await files.readStage(); XCTAssertTrue(stage.isEmpty)
                let original = try await files.readSource(); XCTAssertEqual(original, files.bytes)
                XCTAssertTrue(client.foundationDrained)
            }
        }
    }

    func testSignedWorkerProducesActualRoundTripAndCleanDrain() async throws {
        try await withFiles { files, client in
            let reply = try await client.execute(files.request(), credential: nil, sources: [files.source], stages: [files.stage])
            XCTAssertNil(reply.error)
            let receipt = try XCTUnwrap(reply.stage)
            let output = try await files.readStage()
            XCTAssertEqual(receipt.contentHash, stageTestHash(output))
            XCTAssertEqual(receipt.byteCount, Int64(output.count))
            XCTAssertTrue(output.starts(with: Data("%PDF-".utf8)))
            XCTAssertTrue(client.foundationDrained)
            XCTAssertEqual(reply.inspection?.pageCount, 1)
            XCTAssertEqual(reply.inspection?.signatureCount, 0)
            XCTAssertNotNil(reply.cleanup)
            let sourceReadback = try await files.readSource(); XCTAssertEqual(sourceReadback, files.bytes)
        }
    }
    func testInspectionDoesNotWriteStageAndReportsAbsentSignature() async throws {
        try await withFiles { files, client in
            let reply = try await client.execute(files.request(phase: .inspect), credential: nil, sources: [files.source], stages: [])
            XCTAssertNil(reply.error); XCTAssertEqual(reply.inspection?.signatureCount, 0)
            XCTAssertNil(reply.stage); XCTAssertTrue(client.foundationDrained)
            let stageReadback = try await files.readStage(); XCTAssertEqual(stageReadback, Data())
        }
    }
    func testMissingCredentialAndWrongCredentialAreDistinctCleanRefusals() async throws {
        let encrypted = try await StageTestFiles.protected(allowEdit: true)
        for (password, code) in [(Optional<String>.none, OperationErrorCode.passwordRequired), ("incorrect", .authenticationFailed)] {
            try await withFiles(bytes: encrypted) { files, client in
                let secret = try password.map { try EphemeralPDFCredential(password: $0) }
                let reply = try await client.execute(files.request(), credential: secret, sources: [files.source], stages: [files.stage])
                XCTAssertEqual(reply.error?.code, code); XCTAssertNil(reply.stage)
                XCTAssertTrue(client.foundationDrained); let stageReadback = try await files.readStage(); XCTAssertEqual(stageReadback, Data())
            }
        }
    }
    func testFreshAuthenticationObservesUserAndOwnerWithoutRoleEscalation() async throws {
        let encrypted = try await StageTestFiles.protected(allowEdit: true)
        for (password, role) in [("fixture-user", AuthenticatedRole.user), ("fixture-owner", .owner)] {
            try await withFiles(bytes: encrypted) { files, client in
                let reply = try await client.execute(files.request(phase: .inspect), credential: EphemeralPDFCredential(password: password),
                    sources: [files.source], stages: [])
                XCTAssertNil(reply.error); XCTAssertEqual(reply.inspection?.permissions.authenticatedRole, role)
                XCTAssertEqual(reply.inspection?.permissions.encrypted, true)
            }
        }
    }
    func testOwnerCannotBypassAuthoredEditRestriction() async throws {
        try await withFiles(bytes: StageTestFiles.protected(allowEdit: false)) { files, client in
            let reply = try await client.execute(files.request(), credential: EphemeralPDFCredential(password: "fixture-owner"),
                sources: [files.source], stages: [files.stage])
            XCTAssertEqual(reply.error?.code, .permissionDenied); XCTAssertNil(reply.stage)
            let stageReadback = try await files.readStage(); XCTAssertEqual(stageReadback, Data()); XCTAssertTrue(client.foundationDrained)
        }
    }
    func testPositiveProtectedStageRetainsProtectionOrExplicitlyRefusesLoss() async throws {
        // This is a safety assertion, not positive-path qualification. The next
        // dedicated test intentionally requires an actual protected success.
        try await withFiles(bytes: StageTestFiles.protected(allowEdit: true)) { files, client in
            let reply = try await client.execute(files.request(), credential: EphemeralPDFCredential(password: "fixture-user"),
                sources: [files.source], stages: [files.stage])
            if reply.error != nil {
                XCTAssertTrue([OperationErrorCode.fidelityRequiresReview, .verificationFailed, .unsupportedContent].contains(reply.error!.code))
                XCTAssertNil(reply.stage); let stageReadback = try await files.readStage(); XCTAssertEqual(stageReadback, Data())
            } else {
                let data = try await files.readStage()
                let fresh = try XCTUnwrap(PDFDocument(data: data)); XCTAssertTrue(fresh.isEncrypted); XCTAssertTrue(fresh.isLocked)
                XCTAssertFalse(fresh.unlock(withPassword: "incorrect"))
                XCTAssertTrue(fresh.unlock(withPassword: "fixture-user"))
            }
        }
    }
    func testProtectedPositiveQualificationRequiresRealProtectedSuccess() async throws {
        try await withFiles(bytes: StageTestFiles.protected(allowEdit: true)) { files, client in
            let reply = try await client.execute(files.request(), credential: EphemeralPDFCredential(password: "fixture-owner"),
                sources: [files.source], stages: [files.stage])
            XCTAssertNil(reply.error, "A refusal does not qualify the positive protected path")
            XCTAssertNotNil(reply.stage)
            let output = try await files.readStage()
            let fresh = try XCTUnwrap(PDFDocument(data: output))
            XCTAssertTrue(fresh.isEncrypted); XCTAssertTrue(fresh.isLocked)
            XCTAssertTrue(fresh.unlock(withPassword: "fixture-user"))
            for (password, role) in [("fixture-user", AuthenticatedRole.user), ("fixture-owner", .owner)] {
                let originalRole = try XCTUnwrap(PDFDocument(data: files.bytes))
                let outputRole = try XCTUnwrap(PDFDocument(data: output))
                XCTAssertTrue(originalRole.unlock(withPassword: password)); XCTAssertTrue(outputRole.unlock(withPassword: password))
                XCTAssertEqual(originalRole.permissionsStatus, role == .user ? .user : .owner); XCTAssertEqual(outputRole.permissionsStatus, originalRole.permissionsStatus)
                XCTAssertEqual(outputRole.accessPermissions, originalRole.accessPermissions)
            }
            let authored = try await client.execute(files.request(phase: .inspect), credential: EphemeralPDFCredential(password: "fixture-owner"),
                sources: [files.source], stages: [])
            XCTAssertNil(authored.error)
            XCTAssertEqual(authored.inspection?.authoredPermissions, reply.inspection?.authoredPermissions)
        }
    }
    func testProtectedPositiveKeepsBothCredentialsAndAuthoredCopyPrintDenials() async throws {
        // PDFKit-authored allow-changes only: copy and print restrictions must
        // remain denied for users, and visible to the worker even for owners.
        let protected = try await StageTestFiles.protected(allowEdit: true, access: PDFAccessPermissions.allowsDocumentChanges.rawValue)
        try await withFiles(bytes: protected) { files, client in
            let reply = try await client.execute(files.request(), credential: EphemeralPDFCredential(password: "fixture-owner"),
                sources: [files.source], stages: [files.stage])
            XCTAssertNil(reply.error, "Restricted protected success remains required")
            XCTAssertNotNil(reply.stage)
            let output = try await files.readStage()
            for (password, role) in [("fixture-user", AuthenticatedRole.user), ("fixture-owner", .owner)] {
                for bytes in [protected, output] {
                    let fresh = try XCTUnwrap(PDFDocument(data: bytes))
                    XCTAssertTrue(fresh.isEncrypted); XCTAssertTrue(fresh.isLocked)
                    XCTAssertFalse(fresh.unlock(withPassword: "incorrect"))
                    XCTAssertTrue(fresh.unlock(withPassword: password))
                    XCTAssertEqual(fresh.permissionsStatus, role == .user ? .user : .owner)
                    if role == .user {
                        XCTAssertTrue(fresh.allowsDocumentChanges)
                        XCTAssertFalse(fresh.allowsCopying); XCTAssertFalse(fresh.allowsPrinting)
                    }
                }
            }
            // Independently reopen both byte products as selected input to a
            // fresh signed inspection, checking original authored bits for BOTH roles.
            var authored: UInt32?
            for bytes in [protected, output] {
                try await withFiles(bytes: bytes) { selected, inspector in
                    for password in ["fixture-user", "fixture-owner"] {
                        let inspected = try await inspector.execute(selected.request(phase: .inspect),
                            credential: EphemeralPDFCredential(password: password), sources: [selected.source], stages: [])
                        XCTAssertNil(inspected.error)
                        let facts = try XCTUnwrap(inspected.inspection)
                        XCTAssertEqual(facts.permissions.authenticatedRole, password == "fixture-user" ? .user : .owner)
                        XCTAssertTrue(facts.permissions.canEdit)
                        XCTAssertFalse(facts.permissions.canCopy); XCTAssertFalse(facts.permissions.canPrint)
                        XCTAssertEqual(facts.authoredPermissions & (1 << 3), 1 << 3)
                        XCTAssertEqual(facts.authoredPermissions & ((1 << 2) | (1 << 4)), 0)
                        if let authored { XCTAssertEqual(facts.authoredPermissions, authored) } else { authored = facts.authoredPermissions }
                    }
                }
            }
        }
    }

    func testSignaturePresenceAndMissingConsentRefuseWithoutMutation() async throws {
        try await withFiles(bytes: StageTestFiles.pdf(signature: true)) { files, client in
            let inspected = try await client.execute(files.request(phase: .inspect), credential: nil, sources: [files.source], stages: [])
            XCTAssertNil(inspected.error); XCTAssertEqual(inspected.inspection?.signatureCount, 1)
            let reply = try await client.execute(files.request(), credential: nil, sources: [files.source], stages: [files.stage])
            XCTAssertEqual(reply.error?.code, .fidelityRequiresReview)
            let stageReadback = try await files.readStage(); XCTAssertEqual(stageReadback, Data()); XCTAssertTrue(client.foundationDrained)
        }
    }
    func testExplicitExactSignatureConsentAllowsNoncertifyingRoundTrip() async throws {
        try await withFiles(bytes: StageTestFiles.pdf(signature: true)) { files, client in
            let inspected = try await client.execute(files.request(phase: .inspect), credential: nil, sources: [files.source], stages: [])
            let facts = try XCTUnwrap(inspected.inspection)
            let request = files.request()
            let warning = try XCTUnwrap(PermissionAuthorizer.warning(for: .edit, request: request.transport.operation,
                source: request.transport.sources[0], inspection: facts.policy))
            // Explicit test-user action: acknowledge that exact displayed warning.
            let consent = FoundationSignatureConsent(SignatureInvalidationConsent(acknowledging: warning))
            let accepted = FoundationStageRequest(transport: request.transport, manifest: request.manifest, phase: .roundTrip, consent: consent)
            let reply = try await client.execute(accepted, credential: nil, sources: [files.source], stages: [files.stage])
            XCTAssertNil(reply.error); XCTAssertNotNil(reply.stage); XCTAssertTrue(client.foundationDrained)
        }
    }
    func testDocMDPDoesNotBecomePermissionThroughConsent() async throws {
        try await withFiles(bytes: StageTestFiles.pdf(signature: true, docMDP: 3)) { files, client in
            let inspected = try await client.execute(files.request(phase: .inspect), credential: nil, sources: [files.source], stages: [])
            let facts = try XCTUnwrap(inspected.inspection)
            let request = files.request()
            let warning = try XCTUnwrap(PermissionAuthorizer.warning(for: .edit, request: request.transport.operation,
                source: request.transport.sources[0], inspection: facts.policy))
            let accepted = FoundationStageRequest(transport: request.transport, manifest: request.manifest, phase: .roundTrip,
                consent: FoundationSignatureConsent(SignatureInvalidationConsent(acknowledging: warning)))
            let reply = try await client.execute(accepted, credential: nil, sources: [files.source], stages: [files.stage])
            XCTAssertEqual(reply.error?.code, .permissionDenied); let stageReadback = try await files.readStage(); XCTAssertEqual(stageReadback, Data())
        }
    }
    func testUnknownDocMDPRefusesInspection() async throws {
        try await withFiles(bytes: StageTestFiles.pdf(signature: true, docMDP: 9)) { files, client in
            let reply = try await client.execute(files.request(phase: .inspect), credential: nil, sources: [files.source], stages: [])
            XCTAssertNotNil(reply.error); XCTAssertNil(reply.inspection); XCTAssertTrue(client.foundationDrained)
        }
    }
    func testNativePageCountMustMatchCommittedManifest() async throws {
        try await withFiles { files, client in
            let valid = files.request()
            let bad = FoundationStageRequest(transport: valid.transport,
                manifest: PageManifest(pageIDs: valid.manifest.pageIDs + [PageID(rawValue: UUID())]), phase: .roundTrip)
            let reply = try await client.execute(bad, credential: nil, sources: [files.source], stages: [files.stage])
            XCTAssertEqual(reply.error?.code, .verificationFailed); XCTAssertNil(reply.stage)
            let stageReadback = try await files.readStage(); XCTAssertEqual(stageReadback, Data())
        }
    }
    func testCancellationNeverPublishesAnIncompleteStageAndEventuallyDrains() async throws {
        try await withFiles { files, client in
            let task = Task { try await client.execute(files.request(), credential: nil, sources: [files.source], stages: [files.stage]) }
            task.cancel()
            do { let reply = try await task.value; XCTAssertEqual(reply.error?.code, .cancelled); XCTAssertNil(reply.stage) }
            catch let error as OperationError { XCTAssertTrue([.cancelled, .workerCrashed].contains(error.code)) }
            // Explicit test-owner recovery, no replay of the cancelled operation.
            for _ in 0..<160 {
                if client.foundationDrained { break }
                try? await client.recover()
                try await Task.sleep(for: .milliseconds(100))
            }
            XCTAssertTrue(client.foundationDrained)
            let sourceReadback = try await files.readSource(); XCTAssertEqual(sourceReadback, files.bytes)
        }
    }
    func testStrictSchemaAndConsentBindingsRejectUnknownAuthority() async throws {
        try await withFiles { files, _ in
            let request = files.request()
            let original = try JSONEncoder().encode(request)
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
            for key in ["authenticated", "permissionOverride", "password", "adapter", "cleanup", "foundationMode", "diagnostics"] {
                var changed = json; changed[key] = true
                XCTAssertThrowsError(try WorkerTransportCodec.decode(FoundationStageRequest.self, JSONSerialization.data(withJSONObject: changed)))
            }
            json["manifest"] = ["pageIDs": [["rawValue": UUID().uuidString]], "trusted": true]
            XCTAssertThrowsError(try WorkerTransportCodec.decode(FoundationStageRequest.self, JSONSerialization.data(withJSONObject: json)))
            let warning = SignatureInvalidationWarning(request: request.transport.operation,
                input: RevisionBinding(revisionID: RevisionID(rawValue: UUID()), contentHash: String(repeating: "0", count: 64)), action: .edit)
            let changed = FoundationStageRequest(transport: request.transport, manifest: request.manifest, phase: .roundTrip,
                consent: FoundationSignatureConsent(SignatureInvalidationConsent(acknowledging: warning)))
            XCTAssertThrowsError(try changed.validate())
            XCTAssertEqual(try WorkerTransportCodec.decode(FoundationStageRequest.self, original), request)
        }
    }
    func testCleanupMissingMalformedAndCorrelationNeverCertifyDrain() async throws {
        try await withFiles { files, _ in
            let request = files.request()
            let ack = FoundationStageCleanup(operationID: request.transport.operation.operationID, stageID: request.transport.stage.stageID, received: 2, closed: 2)
            let valid = FoundationStageReply(operationID: ack.operationID, sessionID: request.transport.operation.sessionID,
                revision: request.transport.sources[0].revision, stageID: ack.stageID, inspection: nil, stage: nil,
                error: OperationError(code: .cancelled), cleanup: ack)
            let bytes = try JSONEncoder().encode(valid)
            XCTAssertNoThrow(try FoundationStageReply.decode(bytes, for: request))
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            for change in [0, 1, 2, 3, 4] {
                var altered = json
                switch change {
                case 0: altered.removeValue(forKey: "cleanup")
                case 1: altered["cleanup"] = NSNull()
                case 2: var a = try XCTUnwrap(altered["cleanup"] as? [String: Any]); a["closed"] = 1; altered["cleanup"] = a
                case 3: var a = try XCTUnwrap(altered["cleanup"] as? [String: Any]); a["stageID"] = UUID().uuidString; altered["cleanup"] = a
                default: altered["operationID"] = UUID().uuidString
                }
                XCTAssertThrowsError(try FoundationStageReply.decode(JSONSerialization.data(withJSONObject: altered), for: request))
            }
        }
    }
    func testEphemeralCredentialNeverEncodesInRequestOrDescription() async throws {
        let credential = try EphemeralPDFCredential(password: "test-secret-only")
        XCTAssertFalse(String(describing: credential).contains("test-secret-only"))
        XCTAssertThrowsError(try EphemeralPDFCredential(password: "a\u{0000}b"))
        XCTAssertThrowsError(try EphemeralPDFCredential(password: String(repeating: "a", count: 1_025)))
    }

    func testActualSignedReplyCorruptionLatchesUntilExplicitRecovery() async throws {
        for mode in 0..<3 {
            try await withFiles { files, client in
                client.alterNextFoundationReplyForQualification { data in
                    var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                    if mode == 0 { json.removeValue(forKey: "cleanup") }
                    if mode == 1 { json["cleanup"] = ["operationID": UUID().uuidString, "stageID": UUID().uuidString, "received": 1, "closed": 1] }
                    if mode == 2 { json["cleanup"] = ["operationID": files.transport.operation.operationID.uuidString,
                        "stageID": files.transport.stage.stageID.uuidString, "received": 1, "closed": 0] }
                    return try JSONSerialization.data(withJSONObject: json)
                }
                do {
                    _ = try await client.execute(files.request(phase: .inspect), credential: nil, sources: [files.source], stages: [])
                    XCTFail("Malformed acknowledgement admitted")
                } catch let error as OperationError { XCTAssertEqual(error.code, .verificationFailed) }
                XCTAssertFalse(client.foundationDrained)
                try await client.recover() // Explicit test-owner action, no automatic replay.
                XCTAssertTrue(client.foundationDrained)
            }
        }
    }

    func testBoundedOutputErrorRollsBackAndAcknowledgesCleanup() async throws {
        try await withFiles { files, client in
            let t = files.transport
            let transport = WorkerTransportRequest(schemaVersion: 1, operation: t.operation, sources: t.sources,
                stage: WorkerStageDescriptor(stageID: t.stage.stageID, resourceIdentifier: t.stage.resourceIdentifier, byteLimit: 8))
            let request = FoundationStageRequest(transport: transport, manifest: files.manifest, phase: .roundTrip)
            let reply = try await client.execute(request, credential: nil, sources: [files.source], stages: [files.stage])
            XCTAssertEqual(reply.error?.code, .resourceLimit); XCTAssertNil(reply.stage)
            let readback = try await files.readStage(); XCTAssertTrue(readback.isEmpty)
            XCTAssertTrue(client.foundationDrained)
        }
    }

    func testNativeOwnerFactsKeepAllAuthoredActionDenials() async throws {
        try await withFiles(bytes: StageTestFiles.protected(allowEdit: false, access: 0)) { files, client in
            let reply = try await client.execute(files.request(phase: .inspect), credential: EphemeralPDFCredential(password: "fixture-owner"),
                sources: [files.source], stages: [])
            XCTAssertNil(reply.error)
            let inspection = try XCTUnwrap(reply.inspection)
            XCTAssertEqual(inspection.permissions.authenticatedRole, .owner)
            for action in PermissionAction.allCases where action != .removeProtection {
                XCTAssertThrowsError(try inspection.permissions.authorize(action), "Owner bypassed authored action \(action)")
            }
        }
    }

    func testActualStagePreservesFormsLinksAndMetadata() async throws {
        let rich = try await Task.detached {
            try autoreleasepool {
                let document = try XCTUnwrap(PDFDocument(data: StageTestFiles.pdf()))
                let page = try XCTUnwrap(document.page(at: 0))
                let field = PDFAnnotation(bounds: CGRect(x: 10, y: 10, width: 60, height: 20), forType: .widget, withProperties: nil)
                field.widgetFieldType = .text; field.fieldName = "field"; field.widgetStringValue = "kept"
                let link = PDFAnnotation(bounds: CGRect(x: 10, y: 80, width: 100, height: 20), forType: .link, withProperties: nil)
                link.url = URL(string: "https://example.invalid/kept")
                page.addAnnotation(field); page.addAnnotation(link)
                return try XCTUnwrap(document.dataRepresentation())
            }
        }.value
        try await withFiles(bytes: rich) { files, client in
            let reply = try await client.execute(files.request(), credential: nil, sources: [files.source], stages: [files.stage])
            #if DEBUG
            let observation = try XCTUnwrap(client.lastFoundationObservationForQualification)
            let categories = observation.diagnostics
            XCTAssertLessThanOrEqual(categories.count, 4)
            XCTAssertTrue(categories.allSatisfy(\.isFixed))
            if reply.error?.code == .fidelityRequiresReview { XCTAssertFalse(categories.isEmpty, "Fidelity refusal requires a fixed category") }
            XCTAssertNil(reply.error, "Fixed foundation categories: \(categories)")
            #else
            XCTAssertNil(reply.error)
            #endif
            XCTAssertNotNil(reply.stage)
            let data = try await files.readStage()
            try await Task.detached { try FoundationStageHostIO.compare(rich, data, credential: nil, pages: 1) }.value
        }
    }

    func testSourceHashMismatchRefusesBeforeStageWrite() async throws {
        try await withFiles { files, client in
            let original = files.transport, primary = original.sources[0]
            let changed = WorkerSourceDescriptor(operationID: primary.operationID, sessionID: primary.sessionID,
                revision: RevisionBinding(revisionID: primary.revision.revisionID, contentHash: String(repeating: "0", count: 64)),
                identity: SourceIdentity(resourceIdentifier: primary.identity.resourceIdentifier, contentHash: String(repeating: "0", count: 64)),
                byteCount: primary.byteCount)
            let request = FoundationStageRequest(transport: WorkerTransportRequest(schemaVersion: 1, operation: original.operation,
                sources: [changed], stage: original.stage), manifest: files.manifest, phase: .roundTrip)
            let reply = try await client.execute(request, credential: nil, sources: [files.source], stages: [files.stage])
            XCTAssertEqual(reply.error?.code, .sourceChanged); XCTAssertNil(reply.stage)
            let readback = try await files.readStage(); XCTAssertTrue(readback.isEmpty)
            XCTAssertTrue(client.foundationDrained)
        }
    }

    func testDeliberateMetadataFormAndLinkLossBlocksHostReadback() async throws {
        try await Task.detached {
            try autoreleasepool {
                let original = try XCTUnwrap(PDFDocument(data: StageTestFiles.pdf()))
                let page = try XCTUnwrap(original.page(at: 0))
                let field = PDFAnnotation(bounds: CGRect(x: 10, y: 10, width: 60, height: 20), forType: .widget, withProperties: nil)
                field.widgetFieldType = .text; field.fieldName = "fixture"; field.widgetStringValue = "original"
                let link = PDFAnnotation(bounds: CGRect(x: 20, y: 60, width: 80, height: 20), forType: .link, withProperties: nil)
                link.url = URL(string: "https://example.invalid/fixture")
                page.addAnnotation(field); page.addAnnotation(link)
                let baseline = try XCTUnwrap(original.dataRepresentation())
                for loss in 0..<3 {
                    let changed = try XCTUnwrap(PDFDocument(data: baseline)), p = try XCTUnwrap(changed.page(at: 0))
                    if loss == 0 { changed.documentAttributes = [:] }
                    if loss == 1 { p.annotations.first(where: { $0.widgetFieldType == .text })?.widgetStringValue = "lost" }
                    if loss == 2, let annotation = p.annotations.first(where: { $0.url != nil }) { p.removeAnnotation(annotation) }
                    let output = try XCTUnwrap(changed.dataRepresentation())
                    XCTAssertThrowsError(try FoundationStageHostIO.compare(baseline, output, credential: nil, pages: 1))
                }
            }
        }.value
    }

    func testNormalHostUsesCommittedSnapshotAndActualReadbackBeforeNewCopy() async throws {
        try await withFiles { files, client in
            let workspace = files.root.appendingPathComponent("workspace")
            try await Task.detached {
                try FileManager.default.createDirectory(at: workspace.appendingPathComponent("incoming"),
                    withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                guard FileManager.default.createFile(atPath: workspace.appendingPathComponent("incoming/source.pdf").path,
                    contents: files.bytes, attributes: [.posixPermissions: 0o600]) else { throw OperationError(code: .verificationFailed) }
            }.value
            let store = SessionStore(rootURL: workspace)
            let source = files.transport.sources[0], operation = files.transport.operation
            let revision = DocumentRevision(schemaVersion: 1, revisionID: source.revision.revisionID, parentRevisionID: nil,
                contentHash: source.revision.contentHash,
                privateRelativePath: PrivateRelativePath(rawValue: "snapshots/" + source.revision.revisionID.rawValue.uuidString.lowercased() + ".pdf"),
                byteCount: source.byteCount, pageManifest: files.manifest, createdAt: Date(),
                triggeringOperationID: operation.operationID, verificationState: .verified)
            let permissions = PermissionSnapshot(encrypted: false, locked: false, authenticatedRole: .owner,
                canCopy: true, canEdit: true, canAnnotate: true, canFill: true, canSign: true, canPrint: true)
            let session = DocumentSession(schemaVersion: 1, sessionID: source.sessionID, sourceState: .source,
                sourceGrantID: UUID(), sourceIdentity: source.identity, importedRevisionID: revision.revisionID,
                currentRevisionID: revision.revisionID, savedOutputRevisionID: nil, revisions: [revision],
                pageIDs: files.manifest.pageIDs, titleForUI: "fixture", dirty: false, lockState: .unlocked,
                permissionSnapshot: permissions, recoveryState: .none)
            _ = try await store.importSnapshot(session: session, snapshotFile: PrivateRelativePath(rawValue: "incoming/source.pdf"))
            let candidate = try await FoundationStageCoordinator(client: client).prepare(store: store, sessionID: source.sessionID,
                expectedBase: revision.revisionID, regenerating: OrderedPageRange(pageIDs: files.manifest.pageIDs),
                privateStageURL: files.root.appendingPathComponent("host-stage.pdf"), credential: nil) { _, _ in
                    XCTFail("Unsigned input must not manufacture a consent prompt"); return nil
                }
            XCTAssertEqual(candidate.manifest, revision.pageManifest)
            let selectedSource = FileAccessSelection(id: UUID(), selectedURL: files.root.appendingPathComponent("source.pdf"), role: .sourceRead)
            let selectedOutput = FileAccessSelection(id: UUID(), selectedURL: files.root.appendingPathComponent("new-copy.pdf"), role: .outputWrite)
            let sourceSnapshot = try await FileGrantStore().readSnapshot(for: selectedSource, operationID: UUID())
            let publisher = OutputPublisher(grants: FileGrantStore(), privateWorkspaceURL: files.root,
                ioObserver: FileAccessNoopIOObserver(), diagnostics: StageTestDiagnostics())
            let result = try await ExportCoordinator(publisher: publisher).publish(OutputPublicationRequest(transactionID: UUID(),
                source: selectedSource, expectedSource: sourceSnapshot.fingerprint, destination: selectedOutput,
                artifact: candidate.artifact, intent: .newCopy))
            XCTAssertEqual(result.outputSHA256, candidate.artifact.sha256)
            let original = try await files.readSource(); XCTAssertEqual(original, files.bytes)
        }
    }

    func testNonemptyTextGraphicsImagesAndPageOrderSurviveActualFoundationStage() async throws {
        let input = StageTestFiles.contentPDF()
        let expected = try StageTestFiles.contentAudit(input, tokens: ["B FIRST", "B SECOND"])
        XCTAssertNotEqual(expected[0], expected[1])
        try await withFiles(bytes: input, pageCount: 2) { files, client in
            let reply = try await client.execute(files.request(), credential: nil, sources: [files.source], stages: [files.stage])
            XCTAssertNil(reply.error); XCTAssertNotNil(reply.stage)
            let output = try await files.readStage()
            XCTAssertEqual(try StageTestFiles.contentAudit(output, tokens: ["B FIRST", "B SECOND"]), expected)
            XCTAssertTrue(client.foundationDrained)
        }
    }

    func testHostUsesDifferentCommittedMultipageBAndRefusesStaleA() async throws {
        try await withFiles(bytes: StageTestFiles.contentPDF(variant: "A"), pageCount: 2) { files, client in
            let (store, a) = try await files.importedStore()
            let bBytes = StageTestFiles.contentPDF(reversed: true, variant: "B")
            let bID = RevisionID(rawValue: UUID()), bPages = Array(files.manifest.pageIDs.reversed())
            let b = DocumentRevision(schemaVersion: 1, revisionID: bID, parentRevisionID: a.revisionID,
                contentHash: stageTestHash(bBytes), privateRelativePath: PrivateRelativePath(rawValue: "snapshots/" + bID.rawValue.uuidString.lowercased() + ".pdf"),
                byteCount: Int64(bBytes.count), pageManifest: PageManifest(pageIDs: bPages), createdAt: Date(),
                triggeringOperationID: UUID(), verificationState: .verified)
            let ingress = PrivateRelativePath(rawValue: "incoming/b.pdf")
            try bBytes.write(to: files.root.appendingPathComponent("workspace/" + ingress.rawValue))
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: files.root.appendingPathComponent("workspace/" + ingress.rawValue).path)
            let delta = EditDelta(schemaVersion: 1, baseRevisionID: a.revisionID, newRevisionID: bID,
                affectedPageIDs: bPages, affectedResourceIDs: [], undoRevisionID: a.revisionID,
                preservationReport: PreservationReport(preserved: [], lost: []), warnings: [])
            _ = try await store.commit(sessionID: files.transport.operation.sessionID, expectedBase: a.revisionID,
                revision: b, delta: delta, snapshotFile: ingress)
            let coordinator = FoundationStageCoordinator(client: client)
            let candidate = try await coordinator.prepare(store: store, sessionID: files.transport.operation.sessionID,
                expectedBase: bID, regenerating: OrderedPageRange(pageIDs: bPages),
                privateStageURL: files.root.appendingPathComponent("committed-b.pdf"), credential: nil) { _, _ in
                    XCTFail("Unsigned committed B must not prompt"); return nil
                }
            XCTAssertEqual(candidate.base, b); XCTAssertEqual(candidate.manifest.pageIDs, bPages)
            let actual = try Data(contentsOf: candidate.artifact.url)
            XCTAssertEqual(try StageTestFiles.contentAudit(actual, tokens: ["B SECOND", "B FIRST"]),
                try StageTestFiles.contentAudit(bBytes, tokens: ["B SECOND", "B FIRST"]))
            let snapshot = try await store.openCommittedSnapshot(sessionID: files.transport.operation.sessionID, expectedBase: bID, operationID: UUID())
            let committed = try FoundationStageHostIO.read(snapshot.handle, limit: b.byteCount)
            try snapshot.handle.close(); XCTAssertEqual(committed, bBytes)
            let before = try client.qualificationSnapshot().submittedJobs
            let staleURL = files.root.appendingPathComponent("stale.pdf")
            do {
                _ = try await coordinator.prepare(store: store, sessionID: files.transport.operation.sessionID, expectedBase: a.revisionID,
                    regenerating: OrderedPageRange(pageIDs: files.manifest.pageIDs), privateStageURL: staleURL, credential: nil) { _, _ in nil }
                XCTFail("Stale A produced candidate")
            } catch let error as OperationError { XCTAssertEqual(error.code, .revisionConflict) }
            XCTAssertFalse(FileManager.default.fileExists(atPath: staleURL.path))
            XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, before)
            let selectedSource = FileAccessSelection(id: UUID(), selectedURL: files.root.appendingPathComponent("source.pdf"), role: .sourceRead)
            let destination = FileAccessSelection(id: UUID(), selectedURL: files.root.appendingPathComponent("published-b.pdf"), role: .outputWrite)
            let fingerprint = try await FileGrantStore().readSnapshot(for: selectedSource, operationID: UUID())
            let publisher = OutputPublisher(grants: FileGrantStore(), privateWorkspaceURL: files.root,
                ioObserver: FileAccessNoopIOObserver(), diagnostics: StageTestDiagnostics())
            _ = try await ExportCoordinator(publisher: publisher).publish(OutputPublicationRequest(transactionID: UUID(),
                source: selectedSource, expectedSource: fingerprint.fingerprint, destination: destination, artifact: candidate.artifact, intent: .newCopy))
            XCTAssertEqual(try Data(contentsOf: files.root.appendingPathComponent("published-b.pdf")), actual)
            let source = try await files.readSource(); XCTAssertEqual(source, files.bytes)
            let current = try await store.snapshot(sessionID: files.transport.operation.sessionID)
            XCTAssertEqual(current.currentRevisionID, bID)
        }
    }

    #if DEBUG
    func testHostActualStageCorruptionProducesNoCandidateOrPublication() async throws {
        try await withFiles { files, client in
            let (store, revision) = try await files.importedStore()
            let stageURL = files.root.appendingPathComponent("host-corrupt.pdf")
            let destination = files.root.appendingPathComponent("must-not-publish.pdf")
            var corruptions = 0
            @MainActor func corrupt(_ bytes: Data) throws -> Data {
                let reply = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
                if reply["stage"] == nil { client.alterNextFoundationReplyForQualification(corrupt); return bytes }
                let fd = Darwin.open(stageURL.path, O_WRONLY | O_CLOEXEC | O_NOFOLLOW)
                guard fd >= 0 else { throw OperationError(code: .verificationFailed) }
                defer { _ = Darwin.close(fd) }
                let changed = Data([0])
                XCTAssertEqual(changed.withUnsafeBytes { pwrite(fd, $0.baseAddress, 1, 0) }, 1)
                corruptions += 1
                return bytes // Keep the real signed receipt/hash, so host byte verification must catch corruption.
            }
            client.alterNextFoundationReplyForQualification(corrupt)
            do {
                _ = try await FoundationStageCoordinator(client: client).prepare(store: store,
                    sessionID: files.transport.operation.sessionID, expectedBase: revision.revisionID,
                    regenerating: OrderedPageRange(pageIDs: files.manifest.pageIDs), privateStageURL: stageURL,
                    credential: nil) { _, _ in nil }
                XCTFail("Corrupted output escaped as a candidate")
            } catch let error as OperationError { XCTAssertEqual(error.code, .verificationFailed) }
            XCTAssertEqual(corruptions, 1)
            XCTAssertFalse(FileManager.default.fileExists(atPath: stageURL.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
            let current = try await store.snapshot(sessionID: files.transport.operation.sessionID)
            XCTAssertEqual(current.currentRevisionID, revision.revisionID)
            let source = try await files.readSource(); XCTAssertEqual(source, files.bytes)
            XCTAssertTrue(client.foundationDrained)
        }
    }

    func testWorkerComparatorNumericEquivalenceAndExactDifferences() async throws {
        let cases: [(FoundationQualificationMode, Bool)] = [
            (.numericEquivalent, true), (.changedNumber, false), (.missingKey, false),
            (.arrayOrder, false), (.changedString, false), (.changedStream, false),
            (.changedStreamFormat, false), (.changedType, false), (.booleanNumber, false)]
        for (mode, matches) in cases {
            try await withFiles { files, client in
                client.armFoundationForQualification(mode)
                let reply = try await client.execute(files.request(phase: .inspect), credential: nil,
                    sources: [files.source], stages: [])
                XCTAssertEqual(reply.error?.code, matches ? nil : .fidelityRequiresReview, mode.rawValue)
                XCTAssertNil(reply.stage)
                let observation = try XCTUnwrap(client.lastFoundationObservationForQualification)
                XCTAssertEqual(observation.comparatorMatched, matches, mode.rawValue)
                XCTAssertTrue(observation.cleanupComplete)
                XCTAssertEqual(observation.closedHandles, 1)
                XCTAssertTrue(client.foundationDrained)
            }
        }
    }

    // SFNT repacking is deliberately NOT accepted: the shipped PDFium full save
    // was observed to keep embedded font program bytes exactly (the rich-fixture
    // difference was the undeclared-/Length EOL delimiter, handled by the
    // independent inventory). Repacked positives must stay refused, every loss
    // pair must refuse, and the native synthetic checks (including the paired
    // delimiter regressions) must pass. Uses the existing changedStream seam.
    func testWorkerFontFile2ContainerEquivalenceAndLossRegressions() async throws {
        try await withFiles { files, client in
            client.armFoundationForQualification(.changedStream)
            let reply = try await client.execute(files.request(phase: .inspect), credential: nil,
                sources: [files.source], stages: [])
            XCTAssertEqual(reply.error?.code, .fidelityRequiresReview)
            XCTAssertNil(reply.stage)
            let observation = try XCTUnwrap(client.lastFoundationObservationForQualification)
            XCTAssertEqual(observation.comparatorMatched, false)
            XCTAssertEqual(observation.diagnostics.map(\.category), ["fontfile2-synthetic-pass",
                "fontfile2-container-loss-pass", "fontfile2-container-equivalence-red", "structure-metadata"])
            XCTAssertTrue(observation.diagnostics.allSatisfy(\.isFixed))
            XCTAssertTrue(observation.cleanupComplete)
            XCTAssertEqual(observation.closedHandles, 1)
            XCTAssertTrue(client.foundationDrained)
        }
    }

    func testWorkerComparatorRejectsDeliberateLossWithAccessibleFixedDiagnostics() async throws {
        for mode in [FoundationQualificationMode.loseMetadata, .loseForm, .loseLink, .reversePages] {
            try await withFiles(bytes: StageTestFiles.contentPDF(rich: true), pageCount: 2) { files, client in
                client.armFoundationForQualification(mode)
                let reply = try await client.execute(files.request(), credential: nil,
                    sources: [files.source], stages: [files.stage])
                XCTAssertEqual(reply.error?.code, .fidelityRequiresReview, mode.rawValue)
                XCTAssertNil(reply.stage)
                let readback = try await files.readStage(); XCTAssertTrue(readback.isEmpty)
                let observation = try XCTUnwrap(client.lastFoundationObservationForQualification)
                XCTAssertEqual(observation.diagnostics.last?.transition, "pdfkit", "Must reach the injected actual transition")
                XCTAssertEqual(observation.diagnostics.last?.category, mode.expectedLossCategory)
                XCTAssertLessThanOrEqual(observation.diagnostics.count, 4)
                XCTAssertTrue(observation.diagnostics.allSatisfy(\.isFixed))
                XCTAssertTrue(observation.cleanupComplete)
                XCTAssertTrue(client.foundationDrained)
            }
        }
    }

    func testFoundationCancellationAfterActualNativeEntryRetainsDrainFence() async throws {
        try await withFiles { files, client in
            client.armFoundationForQualification(.nativeEntered)
            let work = Task { try await client.execute(files.request(), credential: nil, sources: [files.source], stages: [files.stage]) }
            let entered = try await foundationPhase(client, files.transport.operation.operationID, .nativeHeld)
            XCTAssertTrue(entered.nativeEntered); XCTAssertFalse(entered.nativeBalanced)
            XCTAssertEqual(entered.activeNativeJobs, 1); XCTAssertFalse(entered.cleanupComplete)
            XCTAssertFalse(client.foundationDrained)
            let before = try client.qualificationSnapshot()
            do {
                _ = try await client.execute(files.request(phase: .inspect), credential: nil, sources: [files.source], stages: [])
                XCTFail("Second dispatch admitted during native ownership")
            } catch let error as OperationError { XCTAssertEqual(error.code, .resourceLimit) }
            XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, before.submittedJobs)
            work.cancel() // Actual client cancellation/connection abandonment, after native entry.
            do { _ = try await work.value; XCTFail("Cancelled operation succeeded") }
            catch let error as OperationError { XCTAssertEqual(error.code, .cancelled) }
            try await foundationClientReleased(client)
            XCTAssertFalse(client.foundationDrained) // Unknown receiver drain keeps the recovery latch.
            var recovered = false
            for _ in 0..<160 {
                do { try await client.recover(); recovered = true; break } catch let error as OperationError {
                    XCTAssertEqual(error.code, .recoveryRequired)
                }
                try await Task.sleep(for: .milliseconds(25))
            }
            XCTAssertTrue(recovered); XCTAssertTrue(client.foundationDrained)
            let stage = try await files.readStage(); XCTAssertTrue(stage.isEmpty)
            let original = try await files.readSource(); XCTAssertEqual(original, files.bytes)
        }
    }

    func testFoundationCancelAfterActualWriteRollsBackBeforeCleanAcknowledgement() async throws {
        try await withFiles { files, client in
            client.armFoundationForQualification(.afterWrite)
            let work = Task { try await client.execute(files.request(), credential: nil, sources: [files.source], stages: [files.stage]) }
            let held = try await foundationPhase(client, files.transport.operation.operationID, .writeHeld)
            XCTAssertTrue(held.nativeEntered); XCTAssertTrue(held.nativeBalanced)
            XCTAssertTrue(held.wrote); XCTAssertFalse(held.cleanupComplete)
            let partial = try await files.readStage(); XCTAssertFalse(partial.isEmpty)
            XCTAssertFalse(client.foundationDrained)
            _ = try await client.controlFoundationForQualification(files.transport.operation.operationID, action: "cancel")
            let reply = try await work.value
            XCTAssertEqual(reply.error?.code, .cancelled); XCTAssertNil(reply.stage); XCTAssertNotNil(reply.cleanup)
            let final = try await files.readStage(); XCTAssertTrue(final.isEmpty)
            let end = try XCTUnwrap(client.lastFoundationObservationForQualification)
            XCTAssertEqual(end.rollbackAttempts, 1); XCTAssertEqual(end.closePasses, 1)
            XCTAssertEqual(end.closedHandles, 2); XCTAssertTrue(end.cleanupComplete)
            XCTAssertTrue(client.foundationDrained)
        }
    }

    func testFoundationRollbackAndCloseHoldsCannotAcknowledgeOrDispatchEarly() async throws {
        for (mode, phase) in [(FoundationQualificationMode.beforeRollback, FoundationQualificationPhase.rollbackHeld), (.beforeClose, .closeHeld)] {
            try await withFiles { files, client in
                client.armFoundationForQualification(mode)
                let work = Task { try await client.execute(files.request(), credential: nil, sources: [files.source], stages: [files.stage]) }
                _ = try await foundationPhase(client, files.transport.operation.operationID, phase)
                let before = try client.qualificationSnapshot()
                XCTAssertEqual(before.terminalResumptions, 0); XCTAssertEqual(before.ownedHandleCount, 2)
                XCTAssertFalse(client.foundationDrained)
                let stage = try await files.readStage()
                XCTAssertEqual(stage.isEmpty, mode == .beforeClose) // Close follows actual rollback.
                do { try await client.recover(); XCTFail("Held cleanup admitted recovery") } catch {}
                do {
                    _ = try await client.execute(files.request(phase: .inspect), credential: nil, sources: [files.source], stages: [])
                    XCTFail("Held cleanup admitted dispatch")
                } catch let error as OperationError { XCTAssertEqual(error.code, .resourceLimit) }
                XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, 1)
                _ = try await client.controlFoundationForQualification(files.transport.operation.operationID, action: "release")
                let result = try await work.value
                XCTAssertEqual(result.error?.code, .verificationFailed); XCTAssertNil(result.stage)
                XCTAssertNotNil(result.cleanup); XCTAssertTrue(client.foundationDrained)
                let end = try XCTUnwrap(client.lastFoundationObservationForQualification)
                XCTAssertEqual(end.rollbackAttempts, 1); XCTAssertEqual(end.closePasses, 1)
                XCTAssertEqual(end.closedHandles, 2)
                let empty = try await files.readStage(); XCTAssertTrue(empty.isEmpty)
            }
        }
    }

    func testFoundationCleanupWatchdogTerminatesAndRecoveryNeverReplaysQueuedWork() async throws {
        for mode in [FoundationQualificationMode.stallRollback, .stallClose] {
            let a = try await StageTestFiles.create(StageTestFiles.pdf())
            let b = try await StageTestFiles.create(StageTestFiles.pdf())
            let fresh = try await StageTestFiles.create(StageTestFiles.pdf())
            let client = DocumentWorkerClient()
            let lane = try OperationScheduler<FoundationStageReply> { request, _ in
                let f = request.operationID == a.transport.operation.operationID ? a :
                    (request.operationID == b.transport.operation.operationID ? b : fresh)
                do {
                    let value = try await client.execute(f.request(), credential: nil, sources: [f.source], stages: [f.stage])
                    let drained = await client.foundationDrained
                    if let error = value.error { return SchedulerCompletion(result: .failure(error), drain: .recoveryRequired) }
                    return SchedulerCompletion(result: .success(value), drain: drained ? .drained : .recoveryRequired)
                } catch { return SchedulerCompletion(result: .failure((error as? OperationError) ?? OperationError(code: .verificationFailed)), drain: .recoveryRequired) }
            }
            do {
                client.armFoundationForQualification(mode)
                try await lane.submit(a.transport.operation)
                let held = try await foundationPhase(client, a.transport.operation.operationID, mode == .stallRollback ? .rollbackHeld : .closeHeld)
                XCTAssertTrue(held.wrote); XCTAssertTrue(held.nativeBalanced)
                try await lane.submit(b.transport.operation)
                XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, 1)
                XCTAssertEqual(try client.qualificationSnapshot().terminalResumptions, 0)
                let queued = await lane.snapshot(for: b.transport.operation.operationID)
                XCTAssertNil(queued?.result); XCTAssertEqual(queued?.events.count, 1)
                do { try await lane.recoverAfterUserAction { try await client.recover() }; XCTFail("Early recovery succeeded") } catch {}
                let failed = try await lane.value(for: a.transport.operation.operationID)
                switch failed { case .failure(let error): XCTAssertEqual(error.code, .workerCrashed)
                case .success: XCTFail("Stalled cleanup returned success") }
                var dead = false
                for _ in 0..<80 {
                    errno = 0
                    if kill(held.processID, 0) == -1 && errno == ESRCH { dead = true; break }
                    try await Task.sleep(for: .milliseconds(50))
                }
                XCTAssertTrue(dead, "Actual signed helper PID must terminate by its watchdog")
                XCTAssertFalse(client.foundationDrained)
                XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, 1)
                try await lane.recoverAfterUserAction { try await client.recover() }
                let retired = try await lane.value(for: b.transport.operation.operationID)
                switch retired { case .failure(let error): XCTAssertEqual(error.code, .recoveryRequired)
                case .success: XCTFail("Old queued request replayed") }
                do {
                    _ = try await client.execute(a.request(), credential: nil, sources: [a.source], stages: [a.stage])
                    XCTFail("Pre-recovery operation ID was replayed")
                } catch let error as OperationError { XCTAssertEqual(error.code, .recoveryRequired) }
                XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, 1)
                let freshResult = try await lane.perform(fresh.transport.operation)
                XCTAssertNil(try freshResult.get().error)
                XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, 2)
                let untouched = try await b.readStage(); XCTAssertTrue(untouched.isEmpty)
                let original = try await a.readSource(); XCTAssertEqual(original, a.bytes)
                let closed = await lane.close(); XCTAssertTrue(closed)
            } catch {
                _ = try? await client.controlFoundationForQualification(a.transport.operation.operationID, action: "release")
                _ = await lane.close(); client.close()
                try? await a.close(); try? await b.close(); try? await fresh.close()
                throw error
            }
            client.close(); try await a.close(); try await b.close(); try await fresh.close()
        }
    }

    private func foundationPhase(_ client: DocumentWorkerClient, _ id: UUID, _ phase: FoundationQualificationPhase) async throws -> FoundationQualificationObservation {
        for _ in 0..<240 {
            do {
                if let value = try await client.controlFoundationForQualification(id, action: "observe"), value.phase == phase { return value }
            } catch let error as OperationError {
                // The one arming RPC owns this same control slot until acknowledged.
                if error.code != .resourceLimit { throw error }
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        _ = try? await client.controlFoundationForQualification(id, action: "release")
        XCTFail("Actual foundation lifecycle checkpoint was not reached")
        throw OperationError(code: .verificationFailed)
    }
    private func foundationClientReleased(_ client: DocumentWorkerClient) async throws {
        for _ in 0..<240 {
            if try client.qualificationSnapshot().ownedHandleCount == 0 { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw OperationError(code: .verificationFailed)
    }
    #endif

    private func withFiles(bytes: Data? = nil, pageCount: Int = 1, _ body: @MainActor (StageTestFiles, DocumentWorkerClient) async throws -> Void) async throws {
        let files = try await StageTestFiles.create(bytes ?? StageTestFiles.pdf(), pageCount: pageCount)
        let client = DocumentWorkerClient()
        do { try await body(files, client) }
        catch { client.close(); try? await files.close(); throw error }
        client.close(); try await files.close()
    }
}

private nonisolated struct StageTestDiagnostics: OutputPublicationDiagnosticSink {
    func emit(_ value: RedactedDiagnostic) async {}
}

private nonisolated func stageTestHash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
private nonisolated struct StageTestFiles: Sendable {
    let root: URL, source: FileHandle, stage: FileHandle, bytes: Data
    let transport: WorkerTransportRequest, manifest: PageManifest
    func request(phase: FoundationStagePhase = .roundTrip) -> FoundationStageRequest {
        FoundationStageRequest(transport: transport, manifest: manifest, phase: phase)
    }
    func readStage() async throws -> Data { try await read(stage) }
    func readSource() async throws -> Data { try await read(source) }
    private func read(_ handle: FileHandle) async throws -> Data {
        try await Task.detached {
            var s = stat(); guard fstat(handle.fileDescriptor, &s) == 0 else { throw OperationError(code: .verificationFailed) }
            var bytes = Data(count: Int(s.st_size))
            let count = bytes.withUnsafeMutableBytes { pread(handle.fileDescriptor, $0.baseAddress, $0.count, 0) }
            guard count == bytes.count else { throw OperationError(code: .verificationFailed) }
            return bytes
        }.value
    }
    func close() async throws {
        try await Task.detached { try source.close(); try stage.close(); try FileManager.default.removeItem(at: root) }.value
    }
    static func create(_ bytes: Data, pageCount: Int = 1) async throws -> Self {
        try await Task.detached {
            let root = try physicalTestTemporaryDirectory().appendingPathComponent("T015b-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let input = root.appendingPathComponent("source.pdf"), output = root.appendingPathComponent("private.pdf")
            guard FileManager.default.createFile(atPath: input.path, contents: bytes, attributes: [.posixPermissions: 0o600]) else { throw OperationError(code: .verificationFailed) }
            let sourceFD = Darwin.open(input.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
            let stageFD = Darwin.open(output.path, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard sourceFD >= 0, stageFD >= 0 else { throw OperationError(code: .verificationFailed) }
            func identity(_ fd: Int32) throws -> Data {
                var s = stat(); guard fstat(fd, &s) == 0 else { throw OperationError(code: .verificationFailed) }
                return Data([UInt64(UInt32(bitPattern: s.st_dev)), UInt64(s.st_ino)].flatMap { v in (0..<8).reversed().map { UInt8(truncatingIfNeeded: v >> ($0 * 8)) } })
            }
            let pages = (0..<pageCount).map { _ in PageID(rawValue: UUID()) }
            let session = SessionID(rawValue: UUID()), revision = RevisionID(rawValue: UUID())
            let op = OperationRequest(operationID: UUID(), sessionID: session, expectedRevisionID: revision,
                command: .foundationRoundTrip(regenerating: OrderedPageRange(pageIDs: pages)), idempotencyKey: UUID())
            let hash = stageTestHash(bytes)
            let source = WorkerSourceDescriptor(operationID: op.operationID, sessionID: session,
                revision: RevisionBinding(revisionID: revision, contentHash: hash),
                identity: SourceIdentity(resourceIdentifier: try identity(sourceFD), contentHash: hash), byteCount: Int64(bytes.count))
            return Self(root: root, source: FileHandle(fileDescriptor: sourceFD, closeOnDealloc: false),
                stage: FileHandle(fileDescriptor: stageFD, closeOnDealloc: false), bytes: bytes,
                transport: WorkerTransportRequest(schemaVersion: 1, operation: op, sources: [source],
                    stage: WorkerStageDescriptor(stageID: UUID(), resourceIdentifier: try identity(stageFD), byteLimit: WorkerTransportCodec.maximumStageBytes)),
                manifest: PageManifest(pageIDs: pages))
        }.value
    }
    func importedStore() async throws -> (SessionStore, DocumentRevision) {
        let workspace = root.appendingPathComponent("workspace")
        try FileManager.default.createDirectory(at: workspace.appendingPathComponent("incoming"),
            withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try bytes.write(to: workspace.appendingPathComponent("incoming/source.pdf"))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: workspace.appendingPathComponent("incoming/source.pdf").path)
        let source = transport.sources[0]
        let revision = DocumentRevision(schemaVersion: 1, revisionID: source.revision.revisionID, parentRevisionID: nil,
            contentHash: source.revision.contentHash,
            privateRelativePath: PrivateRelativePath(rawValue: "snapshots/" + source.revision.revisionID.rawValue.uuidString.lowercased() + ".pdf"),
            byteCount: source.byteCount, pageManifest: manifest, createdAt: Date(),
            triggeringOperationID: transport.operation.operationID, verificationState: .verified)
        let permissions = PermissionSnapshot(encrypted: false, locked: false, authenticatedRole: .owner,
            canCopy: true, canEdit: true, canAnnotate: true, canFill: true, canSign: true, canPrint: true)
        let session = DocumentSession(schemaVersion: 1, sessionID: source.sessionID, sourceState: .source,
            sourceGrantID: UUID(), sourceIdentity: source.identity, importedRevisionID: revision.revisionID,
            currentRevisionID: revision.revisionID, savedOutputRevisionID: nil, revisions: [revision], pageIDs: manifest.pageIDs,
            titleForUI: "fixture", dirty: false, lockState: .unlocked, permissionSnapshot: permissions, recoveryState: .none)
        let store = SessionStore(rootURL: workspace)
        _ = try await store.importSnapshot(session: session, snapshotFile: PrivateRelativePath(rawValue: "incoming/source.pdf"))
        return (store, revision)
    }
    static func contentAudit(_ bytes: Data, tokens: [String]) throws -> [Data] {
        let doc = try XCTUnwrap(PDFDocument(data: bytes))
        XCTAssertEqual(doc.pageCount, tokens.count)
        var hashes: [Data] = []
        for (index, token) in tokens.enumerated() {
            let page = try XCTUnwrap(doc.page(at: index)), cg = try XCTUnwrap(page.pageRef)
            XCTAssertTrue((page.string ?? "").contains(token))
            var resources: CGPDFDictionaryRef?, xobjects: CGPDFDictionaryRef?
            XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(cg.dictionary), "Resources", &resources))
            XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(resources), "XObject", &xobjects))
            // Inspect every XObject: writers may rename /Im1 while preserving its image.
            var imageCount = 0
            let countPointer = UnsafeMutablePointer<Int>.allocate(capacity: 1)
            countPointer.initialize(to: 0)
            CGPDFDictionaryApplyFunction(try XCTUnwrap(xobjects), { _, object, info in
                var stream: CGPDFStreamRef?
                if CGPDFObjectGetValue(object, .stream, &stream), let stream {
                    var subtype: UnsafePointer<CChar>?
                    if let dictionary = CGPDFStreamGetDictionary(stream),
                       CGPDFDictionaryGetName(dictionary, "Subtype", &subtype),
                       let subtype, String(cString: subtype) == "Image", let info {
                        info.assumingMemoryBound(to: Int.self).pointee += 1
                    }
                }
            }, countPointer)
            imageCount = countPointer.pointee; countPointer.deinitialize(count: 1); countPointer.deallocate()
            XCTAssertEqual(imageCount, 1)
            var pixels = Data(count: 200 * 200 * 4)
            try pixels.withUnsafeMutableBytes { buffer in
                let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: 200, height: 200,
                    bitsPerComponent: 8, bytesPerRow: 800, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
                context.drawPDFPage(cg)
            }
            XCTAssertGreaterThan(Set(pixels).count, 3) // Nonempty colored graphics/image, beyond black text and white paper.
            hashes.append(Data(SHA256.hash(data: pixels)))
        }
        return hashes
    }
    static func protected(allowEdit: Bool, access requestedAccess: UInt? = nil) async throws -> Data {
        try await Task.detached {
            try autoreleasepool {
                guard let document = PDFDocument(data: pdf()) else { throw OperationError(code: .invalidPDF) }
                let access: UInt = requestedAccess ?? (allowEdit ? 255 : 16) // Copy only; owner must still be denied editing.
                guard let data = document.dataRepresentation(options: [
                    PDFDocumentWriteOption.ownerPasswordOption.rawValue: "fixture-owner",
                    PDFDocumentWriteOption.userPasswordOption.rawValue: "fixture-user",
                    PDFDocumentWriteOption.accessPermissionsOption.rawValue: NSNumber(value: access)]) else {
                    throw OperationError(code: .verificationFailed)
                }
                return data
            }
        }.value
    }
    enum CatalogMDP: String, CaseIterable {
        case orphan, malformedPerms, malformedDocMDP, dangling, emptyFields, wrongSignature, missingTransform, transformWithoutCatalog
    }
    static func catalogMDP(_ variant: CatalogMDP) -> Data {
        let signature = "<< /Type /Sig /Filter /Adobe.PPKLite /SubFilter /adbe.pkcs7.detached /ByteRange [0 1 2 1] /Contents <3000> /Reference [<< /TransformMethod /DocMDP /TransformParams << /P 2 /V /1.2 >> >>] >>"
        var catalog = "<< /Type /Catalog /Pages 2 0 R"
        switch variant {
        case .malformedPerms: catalog += " /Perms 42"
        case .malformedDocMDP: catalog += " /Perms << /DocMDP (not a dictionary) >>"
        case .dangling: catalog += " /Perms << /DocMDP 99 0 R >>"
        case .transformWithoutCatalog: break
        default: catalog += " /Perms << /DocMDP 7 0 R >>"
        }
        if variant == .emptyFields { catalog += " /AcroForm << /Fields [] >>" }
        if [.wrongSignature, .missingTransform, .transformWithoutCatalog].contains(variant) {
            catalog += " /AcroForm << /Fields [6 0 R] >>"
        }
        catalog += " >>"
        let form = "<< /FT /Sig /T (fixture) /V " + (variant == .wrongSignature ? "8" : "7") + " 0 R >>"
        let plain = "<< /Type /Sig /Filter /Adobe.PPKLite /SubFilter /adbe.pkcs7.detached /ByteRange [0 1 2 1] /Contents <3000> >>"
        return assemble([catalog, "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Resources << >> /Contents 4 0 R >>",
            "<< /Length 0 >>\nstream\n\nendstream", "<< /Title (Catalog MDP fixture) >>", form,
            variant == .missingTransform ? plain : signature, plain], info: 5)
    }

    static func contentPDF(rich: Bool = false, reversed: Bool = false, variant: String = "B") -> Data {
        let first = "BT /F1 18 Tf 10 170 Td (\(variant) FIRST) Tj ET\n0.2 0.7 0.1 rg 15 40 60 30 re f\nq 40 0 0 40 100 30 cm /Im1 Do Q\n"
        let second = "BT /F1 18 Tf 10 170 Td (\(variant) SECOND) Tj ET\n0.8 0.1 0.4 rg 20 60 30 70 re f\nq 30 0 0 30 120 40 cm /Im1 Do Q\n"
        let resources = "/Resources << /Font << /F1 7 0 R >> /XObject << /Im1 8 0 R >> >>"
        let annotations = rich ? " /Annots [10 0 R 11 0 R]" : ""
        var objects = ["<< /Type /Catalog /Pages 2 0 R" + (rich ? " /AcroForm << /Fields [10 0 R] >>" : "") + " >>",
            "<< /Type /Pages /Kids [" + (reversed ? "4 0 R 3 0 R" : "3 0 R 4 0 R") + "] /Count 2 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] \(resources) /Contents 5 0 R\(annotations) >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] \(resources) /Contents 6 0 R >>",
            "<< /Length \(first.utf8.count) >>\nstream\n\(first)endstream",
            "<< /Length \(second.utf8.count) >>\nstream\n\(second)endstream",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
            "<< /Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /ASCIIHexDecode /Length 25 >>\nstream\nff000000ff000000ffffffff>\nendstream",
            "<< /Title (Rich content fixture) /Author (Synthetic) >>"]
        if rich {
            objects += ["<< /Type /Annot /Subtype /Widget /FT /Tx /T (field) /V (kept) /Rect [10 10 60 30] /P 3 0 R >>",
                "<< /Type /Annot /Subtype /Link /Rect [80 100 170 120] /A << /S /URI /URI (https://example.invalid/kept) >> >>"]
        }
        return assemble(objects, info: 9)
    }
    static func assemble(_ objects: [String], info: Int) -> Data {
        var result = Data("%PDF-1.7\n".utf8), offsets = [0]
        for (index, object) in objects.enumerated() {
            offsets.append(result.count); result.append(Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8))
        }
        let xref = result.count
        result.append(Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8))
        for offset in offsets.dropFirst() { result.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        result.append(Data("trailer\n<< /Size \(objects.count + 1) /Root 1 0 R /Info \(info) 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return result
    }

    static func pdf(signature: Bool = false, docMDP: Int? = nil) -> Data {
        // Synthetic signature contents establish presence only, never cryptographic validity.
        var objects = ["<< /Type /Catalog /Pages 2 0 R" + (signature ? " /AcroForm << /Fields [6 0 R] >>" : "") + (docMDP == nil ? "" : " /Perms << /DocMDP 7 0 R >>") + " >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Resources << >> /Contents 4 0 R >>",
            "<< /Length 0 >>\nstream\n\nendstream", "<< /Title (T015b fixture) >>"]
        if signature {
            objects += ["<< /FT /Sig /T (fixture) /V 7 0 R >>",
                "<< /Type /Sig /Filter /Adobe.PPKLite /SubFilter /adbe.pkcs7.detached /ByteRange [0 1 2 1] /Contents <3000>" +
                    (docMDP.map { " /Reference [<< /TransformMethod /DocMDP /TransformParams << /P \($0) /V /1.2 >> >>]" } ?? "") + " >>"]
        }
        var result = Data("%PDF-1.7\n".utf8), offsets = [0]
        for (index, object) in objects.enumerated() {
            offsets.append(result.count); result.append(Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8))
        }
        let xref = result.count
        result.append(Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8))
        for offset in offsets.dropFirst() { result.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        result.append(Data("trailer\n<< /Size \(objects.count + 1) /Root 1 0 R /Info 5 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return result
    }
}
