import Foundation
import PDFKit
import Testing
@testable import LDUPdf

@Suite("T075 security schema admission (not worker or publication evidence)")
nonisolated struct SecurityTests {
    @Test func protectAdmitsRevisionBoundIntentWithoutSerializingCredentials() throws {
        let wire = try T075SecurityWire()
        // Proposed T075 test contract: the command carries intent, not authority.
        // Password material and authenticated roles come from execution context.
        func protect(_ action: [String: Any], revision: RevisionID = T075SecurityWire.revision,
                     extra: [String: Any] = [:]) throws -> [String: Any] {
            var payload = extra
            payload["revisionID"] = try T075SecurityWire.object(revision)
            payload["command"] = action
            return ["protect": payload]
        }
        let add = ["apply": ["canCopy": false, "canEdit": false, "canAnnotate": false,
                             "canFill": true, "canSign": false, "canPrint": false]]
        guard try wire.admits(protect(add), name: "Protect.run apply") else { return }
        try wire.refuses(protect(add, revision: T075SecurityWire.otherRevision),
                         reason: "protection settings belong to a stale revision")
        try wire.refuses(protect(add, extra: ["ownerPassword": "SYNTHETIC-WIRE-ONLY-CANARY"]),
                         reason: "raw credentials must not enter the serialized request")
    }

    @Test func removeProtectionAdmitsIntentButNotCallerAssertedAuthority() throws {
        let wire = try T075SecurityWire()
        let removal: [String: Any] = ["revisionID": try T075SecurityWire.object(T075SecurityWire.revision),
                                      "command": ["remove": [String: Any]()]]
        guard try wire.admits(["protect": removal], name: "Protect.run remove") else { return }
        var forged = removal
        forged["authenticatedRole"] = "owner"
        try wire.refuses(["protect": forged], reason: "request cannot self-assert owner authority")
    }

    @Test func redactionApplyRequiresReviewedRevisionManifestAndLossConsent() throws {
        let wire = try T075SecurityWire()
        let manifestHash = String(repeating: "a", count: 64)
        let losses = ["searchableText", "vectorEditability", "forms", "links", "metadata"]
        func apply(revision: RevisionID = T075SecurityWire.revision,
                   consentHash: String? = nil, acknowledgedLosses: [String]? = nil,
                   includeConsent: Bool = true) throws -> [String: Any] {
            var payload: [String: Any] = ["revisionID": try T075SecurityWire.object(revision),
                                          "manifestSHA256": manifestHash]
            if includeConsent {
                payload["consent"] = ["manifestSHA256": consentHash ?? manifestHash,
                                      "acknowledgedLosses": acknowledgedLosses ?? losses,
                                      "originalsAndBackupsRemainUnsanitized": true] as [String: Any]
            }
            return ["redact": ["command": ["apply": payload]]]
        }

        guard try wire.admits(apply(), name: "Redact.apply") else { return }
        try wire.refuses(apply(revision: T075SecurityWire.otherRevision), reason: "reviewed revision differs from request")
        try wire.refuses(apply(consentHash: String(repeating: "b", count: 64)), reason: "consent refers to another manifest")
        try wire.refuses(apply(acknowledgedLosses: losses.filter { $0 != "metadata" }),
                         reason: "metadata loss not acknowledged")
        try wire.refuses(apply(includeConsent: false), reason: "no raster-loss consent")
    }

    @Test func sanitizeRequiresConsentForExactRevisionAndDataClasses() throws {
        let wire = try T075SecurityWire()
        let classes = ["metadata"]
        let expandedClasses = ["metadata", "attachments"]
        func sanitize(classes requestedClasses: [String]? = nil,
                      consentedClasses: [String]? = nil,
                      consentRevision: RevisionID = T075SecurityWire.revision,
                      acknowledgesIrreversibility: Bool = true) throws -> [String: Any] {
            ["sanitize": ["revisionID": try T075SecurityWire.object(T075SecurityWire.revision),
                          "classes": requestedClasses ?? classes,
                          "consent": ["revisionID": try T075SecurityWire.object(consentRevision),
                                      "classes": consentedClasses ?? classes,
                                      "acknowledgesIrreversibility": acknowledgesIrreversibility] as [String: Any]]]
        }

        guard try wire.admits(sanitize(), name: "Sanitize.run") else { return }
        try wire.refuses(sanitize(consentRevision: T075SecurityWire.otherRevision),
                         reason: "consent belongs to another revision")
        try wire.refuses(sanitize(acknowledgesIrreversibility: false), reason: "irreversibility not acknowledged")
        let expanded = try sanitize(classes: expandedClasses, consentedClasses: expandedClasses)
        guard try wire.admits(expanded, name: "Sanitize.run with both classes consented") else { return }
        try wire.refuses(sanitize(classes: expandedClasses), reason: "scope exceeds consent")
    }
}

private nonisolated struct T075SecurityWire {
    static let revision = RevisionID(rawValue: uuid(1))
    static let otherRevision = RevisionID(rawValue: uuid(2))
    private let envelope: [String: Any]

    init() throws {
        let page = PageID(rawValue: Self.uuid(5))
        let control = OperationRequest(operationID: Self.uuid(3), sessionID: SessionID(rawValue: Self.uuid(4)),
            expectedRevisionID: Self.revision, command: .extractPages(range: .init(pageIDs: [page])), idempotencyKey: Self.uuid(6))
        try control.validate()
        let encoded = try JSONEncoder().encode(control)
        try #require(JSONDecoder().decode(OperationRequest.self, from: encoded) == control)
        envelope = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    }

    static func object<Value: Encodable>(_ value: Value) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
    }

    func admits(_ command: [String: Any], name: String) throws -> Bool {
        let input = try bytes(replacingCommandWith: command)
        let decoded: OperationRequest
        do {
            decoded = try JSONDecoder().decode(OperationRequest.self, from: input)
            try decoded.validate()
        } catch {
            Issue.record("T075 schema-admission RED for \(name); no worker stage reached: \(error)")
            return false
        }
        try #require(Self.canonical(Self.object(decoded)) == input, "Preserve the command and envelope through decoding")
        return true
    }

    func refuses(_ command: [String: Any], reason: String) throws {
        let input = try bytes(replacingCommandWith: command)
        do {
            let decoded = try JSONDecoder().decode(OperationRequest.self, from: input)
            try decoded.validate()
            Issue.record("Unexpected T075 schema admission: \(reason)")
        } catch is DecodingError {} catch is OperationError {}
    }

    private func bytes(replacingCommandWith command: [String: Any]) throws -> Data {
        var request = envelope
        request["command"] = command
        return try Self.canonical(request)
    }

    private static func canonical(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: .sortedKeys)
    }

    private static func uuid(_ value: Int) -> UUID {
        UUID(uuidString: String(format: "75000000-0000-0000-0000-%012d", value))!
    }
}

@Suite("T075 protection authorization policy (synthetic facts; no Protect.run execution)")
nonisolated struct ProtectionAuthorizationPolicyTests {
    @Test func removalRejectsOwnerInspectionFromAnotherOperation() throws {
        let operationID = UUID(), sessionID = SessionID(rawValue: UUID())
        let revisionID = RevisionID(rawValue: UUID())
        let hash = String(repeating: "a", count: 64)
        let token = SelectionToken(sessionID: sessionID, revisionID: revisionID,
            pageID: PageID(rawValue: UUID()), engineObjectLocator: "synthetic",
            boundingQuads: [], contentFingerprint: hash)
        let request = OperationRequest(operationID: operationID, sessionID: sessionID,
            expectedRevisionID: revisionID, command: .inspectSelection(token: token), idempotencyKey: UUID())
        let revision = RevisionBinding(revisionID: revisionID, contentHash: hash)
        let identity = SourceIdentity(resourceIdentifier: Data(repeating: 1, count: 16), contentHash: hash)
        func descriptor(_ operationID: UUID) -> WorkerSourceDescriptor {
            WorkerSourceDescriptor(operationID: operationID, sessionID: sessionID,
                                   revision: revision, identity: identity, byteCount: 1)
        }
        let source = descriptor(operationID)
        let permissions = PermissionSnapshot(encrypted: true, locked: false, authenticatedRole: .owner,
            canCopy: true, canEdit: true, canAnnotate: true, canFill: true, canSign: true, canPrint: true)
        func authorize(using inspectedSource: WorkerSourceDescriptor) throws {
            let inspection = PermissionInspection(source: inspectedSource, permissions: permissions,
                                                  certificateSignatures: .absent)
            try PermissionAuthorizer.authorize(.removeProtection, request: request, source: source, inspection: inspection)
        }
        try authorize(using: source)
        #expect(throws: OperationError(code: .verificationFailed)) {
            try authorize(using: descriptor(UUID()))
        }
    }

    @Test func removalRequiresApplicableAuthorizationForProtectedSource() throws {
        let operationID = UUID()
        let sessionID = SessionID(rawValue: UUID())
        let revisionID = RevisionID(rawValue: UUID())
        let hash = String(repeating: "a", count: 64)
        let selection = SelectionToken(sessionID: sessionID, revisionID: revisionID,
            pageID: PageID(rawValue: UUID()), engineObjectLocator: "synthetic",
            boundingQuads: [], contentFingerprint: hash)
        let request = OperationRequest(operationID: operationID, sessionID: sessionID,
            expectedRevisionID: revisionID, command: .inspectSelection(token: selection), idempotencyKey: UUID())
        let source = WorkerSourceDescriptor(operationID: operationID, sessionID: sessionID,
            revision: RevisionBinding(revisionID: revisionID, contentHash: hash),
            identity: SourceIdentity(resourceIdentifier: Data(repeating: 1, count: 16), contentHash: hash),
            byteCount: 1)

        func authorize(role: AuthenticatedRole, locked: Bool = false) throws {
            let permissions = PermissionSnapshot(encrypted: true, locked: locked, authenticatedRole: role,
                canCopy: true, canEdit: true, canAnnotate: true, canFill: true, canSign: true, canPrint: true)
            let inspection = PermissionInspection(source: source, permissions: permissions, certificateSignatures: .absent)
            try PermissionAuthorizer.authorize(.removeProtection, request: request, source: source, inspection: inspection)
        }

        try authorize(role: .owner)
        #expect(throws: OperationError(code: .permissionDenied)) { try authorize(role: .user) }
        #expect(throws: OperationError(code: .authenticationFailed)) { try authorize(role: .none) }
        #expect(throws: OperationError(code: .passwordRequired)) { try authorize(role: .none, locked: true) }
    }
}

@Suite("T076 security domain values and dispatch containment")
nonisolated struct SecurityValueTests {
    private let revision = RevisionBinding(revisionID: .init(rawValue: UUID()), contentHash: String(repeating: "a", count: 64))
    private let pageID = PageID(rawValue: UUID())
    private let operationID = UUID()
    private let markID = UUID()
    private let imageHash = String(repeating: "b", count: 64)
    private let region = PDFRect(x: 6, y: 8, width: 4, height: 5)
    private let crop = PDFRect(x: 3, y: 5, width: 30.5, height: 20.5)
    private let media = PDFRect(x: 0, y: 0, width: 60, height: 50)

    @Test func reversibleRedactionMarksRemainDistinctFromManifestAndAppliedRemoval() throws {
        let empty = RedactionMarkDraft(sessionID: .init(rawValue: UUID()), baseRevision: revision, marks: [])
        let regionMark = mark(.region(region))
        let quad = PDFQuad(lowerLeft: .init(x: 6, y: 8), lowerRight: .init(x: 10, y: 8),
                           upperRight: .init(x: 10, y: 13), upperLeft: .init(x: 6, y: 13))
        let quadMark = RedactionMark(markID: UUID(), pageID: pageID, target: .quads([quad]))
        let draft = try empty.adding(regionMark, for: revision).adding(quadMark, for: revision)
        #expect(empty.marks.isEmpty)
        #expect(draft.marks == [regionMark, quadMark])
        let reduced = try draft.removing(markID: markID, for: revision)
        #expect(reduced.marks == [quadMark])
        #expect(try reduced.removing(markID: quadMark.markID, for: revision) == empty)
        #expect(throws: OperationError(code: .unsupportedContent)) { try reduced.removing(markID: markID, for: revision) }
        let stale = RevisionBinding(revisionID: revision.revisionID, contentHash: imageHash)
        #expect(throws: OperationError(code: .revisionConflict)) { try empty.adding(regionMark, for: stale) }
        #expect(throws: OperationError(code: .revisionConflict)) { try draft.removing(markID: markID, for: stale) }

        let command = prepare(draft.marks)
        try roundTrip(command)
        let point = PDFPoint(x: 6, y: 8)
        let collapsed = PDFQuad(lowerLeft: point, lowerRight: point, upperRight: point, upperLeft: point)
        let invalid: [([RedactionMark], OperationErrorCode)] = [
            ([], .unsupportedContent), ([regionMark, regionMark], .unsupportedContent),
            ([mark(.quads([]))], .unsupportedContent), ([mark(.quads([collapsed]))], .unsupportedContent),
            ([mark(.region(.init(x: 0, y: 0, width: 0, height: 5)))], .unsupportedContent),
            ([mark(.quads(Array(repeating: quad, count: 257)))], .resourceLimit),
            (Array(repeating: regionMark, count: 257), .resourceLimit)
        ]
        for (marks, code) in invalid {
            let command = prepare(marks)
            #expect(throws: OperationError(code: code)) { try command.validate() }
            try refusesWire(command, code: code)
        }
    }

    @Test func sanitizedRasterManifestBindsRevisionGeometryDPIMarginsMasksAndImageHashes() throws {
        let baseline = manifest()
        try roundTrip(baseline)
        let digest = try baseline.manifestSHA256()
        let decoded = try WorkerTransportCodec.decode(SanitizedRasterManifest.self, canonical(baseline))
        #expect(try decoded.manifestSHA256() == digest)
        for (dpi, expected) in [(72.0, [31, 21]), (144.0, [61, 41]), (300.0, [128, 86])] {
            for rotation in [0, 90, 180, 270] {
                let swaps = rotation == 90 || rotation == 270
                let page = rasterPage(rotation: rotation, dpi: dpi)
                let value = manifest(render: .init(dpi: dpi, edgeMarginPixels: 2), pages: [page])
                try roundTrip(value)
                #expect(page.outputWidthPoints == (swaps ? 20.5 : 30.5))
                #expect(page.outputHeightPoints == (swaps ? 30.5 : 20.5))
                #expect([page.pixelWidth, page.pixelHeight] == (swaps ? Array(expected.reversed()) : expected))
                if dpi != 72 || rotation != 0 { #expect(try value.manifestSHA256() != digest) }
            }
        }

        let otherPageID = PageID(rawValue: UUID())
        let unmarked = rasterPage(id: otherPageID, masks: [])
        let ordered = manifest(pages: [rasterPage(), unmarked])
        let reordered = manifest(pages: [unmarked, rasterPage()])
        let changedFill = SanitizedRasterRGB8.white
        let variants = [manifest(operation: UUID()), manifest(base: .init(revisionID: .init(rawValue: UUID()), contentHash: revision.contentHash)),
            manifest(base: .init(revisionID: revision.revisionID, contentHash: imageHash)),
            manifest(marks: [.init(markID: UUID(), pageID: pageID, target: .region(region))]),
            manifest(marks: [mark(.region(.init(x: 7, y: 8, width: 4, height: 5)))]),
            manifest(marks: [.init(markID: markID, pageID: otherPageID, target: .region(region))], pages: [rasterPage(id: otherPageID)]),
            manifest(pages: [rasterPage(media: .init(x: 0, y: 0, width: 61, height: 50))]),
            manifest(pages: [rasterPage(crop: .init(x: 4, y: 5, width: 30.5, height: 20.5))]),
            manifest(pages: [rasterPage(crop: .init(x: 3, y: 5, width: 31.5, height: 22.5))]),
            manifest(render: .init(dpi: 72, background: .black, edgeMarginPixels: 2)),
            manifest(render: .init(dpi: 72, fill: changedFill, edgeMarginPixels: 2)),
            manifest(render: .init(dpi: 72, edgeMarginPixels: 3)),
            manifest(pages: [rasterPage(hash: revision.contentHash)]),
            ordered, reordered,
            manifest(losses: Array(RedactionLoss.allCases.reversed()))]
        for value in variants { #expect(try value.manifestSHA256() != digest) }
        #expect(try ordered.manifestSHA256() != reordered.manifestSHA256())
        #expect(throws: OperationError(code: .revisionConflict)) { try ordered.validate(against: trusted(reordered)) }
        #expect(throws: OperationError(code: .revisionConflict)) {
            try baseline.validate(against: trusted(manifest(pages: [rasterPage(rotation: 90)])))
        }

        for value in [manifest(schema: 2), manifest(allowlist: []), manifest(acknowledgesOriginals: false),
                      manifest(pages: [rasterPage(pixelWidth: 32)]), manifest(pages: [rasterPage(pixelHeight: 22)]),
                      manifest(pages: [rasterPage(masks: [])]), manifest(pages: [rasterPage(), rasterPage(id: otherPageID)]),
                      manifest(marks: [mark(.region(.init(x: 7, y: 8, width: 4, height: 5)))], pages: [rasterPage()]),
                      manifest(pages: [rasterPage(masks: [mask(x: 7)])]),
                      manifest(pages: [rasterPage(masks: [mask(x: 6, y: 8, width: 4, height: 5)])]),
                      manifest(pages: [rasterPage(masks: [mask(), mask(fill: .white)])]),
                      manifest(pages: [rasterPage(crop: .init(x: 40, y: 5, width: 30.5, height: 20.5))]),
                      manifest(pages: [rasterPage(masks: [mask(margin: 17)])])] {
            #expect(throws: OperationError.self) { try value.manifestSHA256() }
            try refusesWire(value)
        }
        for invalid in [mask(margin: 0), mask(margin: 17), mask(x: -1), mask(y: -1), mask(width: 0), mask(height: 0)] {
            try refusesWire(invalid, code: .unsupportedContent)
        }
        try refusesWire(rasterPage(masks: [mask(), mask(fill: .white)]), code: .unsupportedContent)
        try refusesWire(rasterPage(masks: [mask(margin: 17)]), code: .unsupportedContent)
        let manifestJSON = try #require(T075SecurityWire.object(baseline) as? [String: Any])
        let renderJSON = try #require(manifestJSON["render"] as? [String: Any])
        let unknownPolicy = renderJSON.merging(["policy": "unknown"]) { _, new in new }
        let invalidPolicyBytes = try JSONSerialization.data(withJSONObject: manifestJSON.merging(["render": unknownPolicy]) { _, new in new })
        #expect(throws: OperationError(code: .unsupportedContent)) {
            try WorkerTransportCodec.decode(SanitizedRasterManifest.self, invalidPolicyBytes)
        }
        try refusesWire(lossConsent(imageHash.uppercased()), code: .unsupportedContent)

        let consent = lossConsent(digest)
        let apply = RedactionApplyCommand(revisionID: revision.revisionID, manifestSHA256: digest, consent: consent)
        try apply.validate(against: baseline, trustedDocument: trusted(baseline))
        #expect(throws: OperationError(code: .revisionConflict)) {
            try apply.validate(against: baseline, trustedDocument: trusted(manifest(base: .init(revisionID: revision.revisionID, contentHash: imageHash))))
        }
        #expect(throws: OperationError(code: .fidelityRequiresReview)) {
            try apply.validate(against: manifest(pages: [rasterPage(hash: revision.contentHash)]), trustedDocument: trusted(baseline))
        }
        try refusesWire(RedactionApplyCommand(revisionID: revision.revisionID,
            manifestSHA256: imageHash.uppercased(), consent: lossConsent(imageHash.uppercased())), code: .unsupportedContent)

        func bind(hash: String? = nil, accounted: Int64 = 200, objects: Int = 5, operation: UUID? = nil,
                  images: [String]? = nil) throws -> VerifiedSanitizedRasterOutput {
            try .bind(manifest: baseline, consent: consent, trustedDocument: trusted(baseline),
                      stageReceipt: .init(contentHash: hash ?? digest, byteCount: 200),
                      verifierEvidence: .init(operationID: operation ?? operationID, baseRevision: revision,
                          candidatePDFSHA256: digest, byteCount: 200, accountedByteCount: accounted, objectCount: objects,
                          decodedPageImageSHA256s: images ?? [imageHash], coreGraphicsRenderSHA256s: [imageHash],
                          pdfKitRenderSHA256s: [imageHash]))
        }
        #expect(try bind().manifest == baseline)
        #expect(throws: OperationError(code: .verificationFailed)) { try bind(hash: imageHash) }
        #expect(throws: OperationError(code: .verificationFailed)) { try bind(accounted: 199) }
        #expect(throws: OperationError(code: .verificationFailed)) { try bind(objects: 6) }
        #expect(throws: OperationError(code: .verificationFailed)) { try bind(operation: UUID()) }
        #expect(throws: OperationError(code: .verificationFailed)) { try bind(images: [revision.contentHash]) }
    }

    @Test func sanitizationScopeConsentAndSeparateRasterFallbackAreClosed() throws {
        let fallbackManifest = manifest(purpose: .sanitizationFallback)
        try roundTrip(fallbackManifest)
        let document = trusted(fallbackManifest)
        let digest = try fallbackManifest.manifestSHA256()
        let fallback = SanitizationRasterFallback(manifestSHA256: digest, consent: lossConsent(digest))
        let plain = sanitize(revision.revisionID)
        let raster = sanitize(revision.revisionID, fallback: fallback)
        try roundTrip(plain)
        try roundTrip(raster)
        let plainJSON = try #require(T075SecurityWire.object(plain) as? [String: Any])
        let rasterJSON = try #require(T075SecurityWire.object(raster) as? [String: Any])
        #expect(plainJSON["rasterFallback"] == nil)
        #expect(rasterJSON["rasterFallback"] != nil)
        let consent = try #require(rasterJSON["consent"] as? [String: Any])
        let fallbackJSON = try #require(rasterJSON["rasterFallback"] as? [String: Any])
        let mutations: [[String: Any]] = [
            ["rasterFallback": NSNull()], ["classes": NSNull()], ["unknown": true],
            ["rasterFallback": fallbackJSON.merging(["manifestSHA256": imageHash.uppercased()]) { _, new in new }],
            ["classes": ["metadata", "metadata"]], ["classes": ["metadata", "hiddenText"]],
            ["classes": ["attachments", "metadata"]],
            ["consent": consent.merging(["acknowledgesIrreversibility": false]) { _, new in new }],
            ["consent": consent.merging(["unknown": true]) { _, new in new }]
        ]
        for changes in mutations {
            let invalid = rasterJSON.merging(changes) { _, new in new }
            let bytes = try JSONSerialization.data(withJSONObject: invalid)
            #expect(throws: OperationError.self) { try WorkerTransportCodec.decode(SanitizeCommand.self, bytes) }
        }
        func report(_ mode: SanitizationExecutionMode, unresolved: [SanitizationDataClass] = [.attachments],
                    base: RevisionBinding? = nil) -> SanitizationScopeReport {
            .init(operationID: operationID, baseRevision: base ?? revision, requestedClasses: plain.classes,
                  verifiedRemovedClasses: unresolved.isEmpty ? plain.classes : [.metadata], unprovableClasses: unresolved,
                  mode: mode, originalsAndBackupsRemainUnsanitized: true)
        }
        let verified = report(.verifiedClassRemoval, unresolved: [])
        try roundTrip(verified)
        try verified.validate(for: plain, trustedDocument: document)
        try refusesWire(report(.verifiedClassRemoval), code: .verificationFailed)
        let reconstruction = report(.consentedRasterReconstruction(manifestSHA256: digest))
        try roundTrip(reconstruction)
        try raster.validate(against: document, fallbackManifest: fallbackManifest)
        try reconstruction.validate(for: raster, trustedDocument: document, fallbackManifest: fallbackManifest)
        #expect(throws: OperationError(code: .fidelityRequiresReview)) {
            try reconstruction.validate(for: plain, trustedDocument: document)
        }
        #expect(throws: OperationError(code: .fidelityRequiresReview)) {
            try reconstruction.validate(for: sanitize(revision.revisionID,
                fallback: .init(manifestSHA256: imageHash, consent: lossConsent(imageHash))),
                trustedDocument: document, fallbackManifest: fallbackManifest)
        }
        #expect(throws: OperationError(code: .revisionConflict)) {
            try raster.validate(against: document, fallbackManifest: manifest(base: .init(revisionID: revision.revisionID,
                contentHash: imageHash), purpose: .sanitizationFallback))
        }
        #expect(throws: OperationError.self) { try raster.validate(against: document, fallbackManifest: manifest()) }
        #expect(throws: OperationError.self) {
            try RedactionApplyCommand(revisionID: revision.revisionID, manifestSHA256: digest, consent: lossConsent(digest))
                .validate(against: fallbackManifest, trustedDocument: document)
        }
        let uppercaseMode = SanitizationExecutionMode.consentedRasterReconstruction(manifestSHA256: imageHash.uppercased())
        try refusesWire(uppercaseMode, code: .unsupportedContent)
        #expect(throws: OperationError(code: .unsupportedContent)) { try report(uppercaseMode).validate() }
        try refusesWire(report(.verifiedClassRemoval, unresolved: [], base: .init(revisionID: revision.revisionID,
            contentHash: revision.contentHash.uppercased())), code: .unsupportedContent)
    }

    @MainActor @Test func admittedSecurityCommandsRefuseLegacyDispatchAndPreserveSessionAndFiles() async throws {
        let root = try physicalTestTemporaryDirectory().appendingPathComponent("T076-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("selected.pdf")
        let copy = root.appendingPathComponent("new.pdf")
        let workspace = root.appendingPathComponent("private")
        let bytes = T048SyntheticPDF.pdf(T048SyntheticPDF.a)
        try bytes.write(to: url, options: .withoutOverwriting)
        let selected = FileAccessSelection(id: UUID(), selectedURL: url, role: .sourceRead)
        let output = FileAccessSelection(id: UUID(), selectedURL: copy, role: .outputWrite)
        let reader = try ReaderDocumentService(store: SessionStore(rootURL: workspace), workspaceURL: workspace, client: DocumentWorkerClient())
        do {
            let opened = try await reader.open(selected)
            let before = try Self.inventory(workspace)
            let revisionID = try #require(opened.currentRevisionID)
            let current = try #require(opened.revisions.first { $0.revisionID == revisionID })
            let openedPageID = try #require(opened.pageIDs.first)
            let binding = RevisionBinding(revisionID: revisionID, contentHash: current.contentHash)
            let mark = RedactionMark(markID: markID, pageID: openedPageID, target: .region(region))
            let digest = try manifest(base: binding, marks: [mark], pages: [rasterPage(id: openedPageID)]).manifestSHA256()
            let restrictions = ProtectionUsageRestrictions(canCopy: false, canEdit: false, canAnnotate: false,
                canFill: false, canSign: false, canPrint: false)
            let commands: [(DocumentCommand, PermissionAction)] = [
                (.protect(.init(revisionID: revisionID, command: .apply(restrictions))), .edit),
                (.protect(.init(revisionID: revisionID, command: .remove)), .removeProtection),
                (.redact(command: .prepare(prepare([mark], revisionID: revisionID))), .annotate),
                (.redact(command: .apply(.init(revisionID: revisionID, manifestSHA256: digest, consent: lossConsent(digest)))), .edit),
                (.sanitize(sanitize(revisionID)), .edit)
            ]
            let inputs: [ReaderDocumentService.Input] = [.open(selected, nil), .query, .bookmarks, .bookmark,
                .save(output), .history(false), .history(true), .close, .presentation(false), .presentation(true),
                .render(.init(pageID: openedPageID, pixelWidth: 32, pixelHeight: 32)),
                .review(.setVisibility(annotationIDs: [UUID()], visible: false), []), .forms(.inventory),
                .pages(output), .comparison, .t101Capabilities]
            let permissions = PermissionSnapshot(encrypted: true, locked: false, authenticatedRole: .owner,
                canCopy: true, canEdit: true, canAnnotate: true, canFill: true, canSign: true, canPrint: true)
            let scheduler = try OperationScheduler<Int> { _, _ in
                Issue.record("Admitted security command reached scheduler execution")
                throw OperationError(code: .verificationFailed)
            }
            let refusal = OperationError(code: .unsupportedContent)
            for (command, action) in commands {
                let request = OperationRequest(operationID: UUID(), sessionID: opened.sessionID,
                    expectedRevisionID: revisionID, command: command, idempotencyKey: UUID())
                try roundTrip(request)
                let source = WorkerSourceDescriptor(operationID: request.operationID, sessionID: opened.sessionID,
                    revision: binding, identity: opened.sourceIdentity ?? .init(resourceIdentifier: Data(repeating: 1, count: 16),
                        contentHash: current.contentHash), byteCount: current.byteCount)
                let transport = WorkerTransportRequest(schemaVersion: 1, operation: request, sources: [source],
                    stage: .init(stageID: UUID(), resourceIdentifier: Data(repeating: 2, count: 16), byteLimit: 1024))
                let transportBytes = try canonical(transport)
                #expect(throws: refusal) { try WorkerTransportCodec.decodeRequest(transportBytes) }
                let stage = FoundationStageRequest(transport: transport, manifest: current.pageManifest, phase: .roundTrip)
                try refusesWire(stage, code: .unsupportedContent)
                for signature in [CertificateSignaturePresence.absent, .present] {
                    let inspection = PermissionInspection(source: source, permissions: permissions, certificateSignatures: signature)
                    #expect(throws: refusal) {
                        try PermissionAuthorizer.authorize(action, request: request, source: source, inspection: inspection)
                    }
                }
                do {
                    let _: Void = try await scheduler.submit(request)
                    Issue.record("Admitted security command entered the scheduler")
                } catch {
                    #expect(error == refusal)
                }
                let scheduled = await scheduler.snapshot(for: request.operationID)
                #expect(scheduled == nil)
                for input in inputs {
                    let expected: OperationError
                    if case .protect(let protection) = command, case .apply = protection.command, case .save = input {
                        expected = OperationError(code: .passwordRequired)
                    } else {
                        expected = refusal
                    }
                    do {
                        let _ = try await reader.perform(request, input: input)
                        Issue.record("Admitted security command unexpectedly succeeded through legacy reader dispatch")
                    } catch {
                        #expect(error as? OperationError == expected)
                    }
                }
                let after = try await reader.snapshot(session: opened.sessionID)
                #expect(after == opened)
                #expect(try Self.inventory(workspace) == before)
                #expect(try Data(contentsOf: url) == bytes)
                #expect(!FileManager.default.fileExists(atPath: copy.path))
                #expect(reader.publicationRequiringInspection == nil)
            }
        } catch {
            let _: Void? = try? await reader.finish()
            throw error
        }
        let _: Void = try await reader.finish()
    }

    private static func inventory(_ root: URL) throws -> [String: Data] {
        let entries = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]))
        var files: [String: Data] = [:]
        for case let url as URL in entries where try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
            files[url.path] = try Data(contentsOf: url)
        }
        return files
    }

    private func mark(_ target: RedactionMarkTarget) -> RedactionMark {
        .init(markID: markID, pageID: pageID, target: target)
    }

    private func prepare(_ marks: [RedactionMark], revisionID: RevisionID? = nil) -> RedactionPrepareCommand {
        .init(revisionID: revisionID ?? revision.revisionID, marks: marks, render: .init(dpi: 72, edgeMarginPixels: 2))
    }

    private func mask(x: Int = 4, y: Int = 6, width: Int = 8, height: Int = 9, margin: Int = 2,
                      fill: SanitizedRasterRGB8 = .black) -> SanitizedRasterPixelMask {
        .init(x: x, y: y, width: width, height: height, edgeMarginPixels: margin, fill: fill)
    }

    private func rasterPage(id: PageID? = nil, media: PDFRect? = nil, crop: PDFRect? = nil, rotation: Int = 0,
                            dpi: Double = 72, pixelWidth: Int? = nil, pixelHeight: Int? = nil,
                            masks: [SanitizedRasterPixelMask]? = nil, hash: String? = nil,
                            pageMarks: [RedactionMark]? = nil, render: SanitizedRasterRenderSettings? = nil) -> SanitizedRasterPageManifest {
        let box = crop ?? self.crop
        let swaps = rotation == 90 || rotation == 270
        let width = swaps ? box.height : box.width
        let height = swaps ? box.width : box.height
        let resolvedID = id ?? pageID
        let geometry = PageGeometry(mediaBox: media ?? self.media, cropBox: box, rotationDegrees: rotation)
        let columns = pixelWidth ?? Int(ceil(width * (dpi / 72)))
        let rows = pixelHeight ?? Int(ceil(height * (dpi / 72)))
        let image = hash ?? imageHash
        let page = SanitizedRasterPageManifest(pageID: resolvedID, sourceGeometry: geometry, outputWidthPoints: width,
            outputHeightPoints: height, pixelWidth: columns, pixelHeight: rows, masks: [], outputImageSHA256: image)
        let marks = pageMarks ?? [RedactionMark(markID: markID, pageID: resolvedID, target: .region(region))]
        let projected = masks ?? ((try? page.expectedMasks(for: marks, render: render ?? .init(dpi: dpi, edgeMarginPixels: 2))) ?? [])
        return .init(pageID: resolvedID, sourceGeometry: geometry, outputWidthPoints: width,
                     outputHeightPoints: height, pixelWidth: columns, pixelHeight: rows, masks: projected, outputImageSHA256: image)
    }

    private func manifest(schema: Int = 1, operation: UUID? = nil, base: RevisionBinding? = nil, marks: [RedactionMark]? = nil,
                          render: SanitizedRasterRenderSettings = .init(dpi: 72, edgeMarginPixels: 2),
                          pages: [SanitizedRasterPageManifest]? = nil,
                          allowlist: [SanitizedPDFObjectClass] = SanitizedPDFObjectClass.imageOnlyAllowlist,
                          losses: [RedactionLoss] = RedactionLoss.allCases, acknowledgesOriginals: Bool = true,
                          purpose: SanitizedRasterPurpose = .redaction) -> SanitizedRasterManifest {
        let resolvedMarks = marks ?? (purpose == .redaction ? [mark(.region(region))] : [])
        return .init(schemaVersion: schema, operationID: operation ?? operationID, baseRevision: base ?? revision, purpose: purpose,
              marks: resolvedMarks, render: render,
              pages: pages ?? [rasterPage(dpi: render.dpi, pageMarks: resolvedMarks.filter { $0.pageID == pageID }, render: render)],
              allowedOutputObjectClasses: allowlist, disclosedLosses: losses, originalsAndBackupsRemainUnsanitized: acknowledgesOriginals)
    }

    private func trusted(_ value: SanitizedRasterManifest) -> SanitizedRasterTrustedDocument {
        .init(revision: value.baseRevision, pages: value.pages.map { .init(pageID: $0.pageID, sourceGeometry: $0.sourceGeometry) })
    }

    private func lossConsent(_ digest: String) -> RedactionLossConsent {
        .init(manifestSHA256: digest, acknowledgedLosses: RedactionLoss.allCases, originalsAndBackupsRemainUnsanitized: true)
    }

    private func sanitize(_ revisionID: RevisionID, fallback: SanitizationRasterFallback? = nil) -> SanitizeCommand {
        let classes: [SanitizationDataClass] = [.metadata, .attachments]
        return .init(revisionID: revisionID, classes: classes,
            consent: .init(revisionID: revisionID, classes: classes, acknowledgesIrreversibility: true), rasterFallback: fallback)
    }

    private func canonical<Value: Encodable>(_ value: Value) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(value)
    }

    private func roundTrip<Value: Codable & Equatable>(_ value: Value) throws {
        let bytes = try canonical(value)
        let decoded = try WorkerTransportCodec.decode(Value.self, bytes)
        #expect(decoded == value)
        #expect(try canonical(decoded) == bytes)
    }

    private func refusesWire<Value: Codable>(_ value: Value, code: OperationErrorCode? = nil) throws {
        let bytes = try canonical(value)
        if let code {
            #expect(throws: OperationError(code: code)) { try WorkerTransportCodec.decode(Value.self, bytes) }
        } else {
            #expect(throws: OperationError.self) { try WorkerTransportCodec.decode(Value.self, bytes) }
        }
    }

    @Test func rasterProjectionUsesDisplayedCoordinatesAcrossRotationsAndDPIs() throws {
        let quad = PDFQuad(lowerLeft: .init(x: 7, y: 9), lowerRight: .init(x: 11, y: 9),
                          upperRight: .init(x: 11, y: 12), upperLeft: .init(x: 7, y: 12))
        let cases: [(Int, PDFRect)] = [
            (0, .init(x: 4, y: 13.5, width: 4, height: 3)),
            (90, .init(x: 4, y: 4, width: 3, height: 4)),
            (180, .init(x: 22.5, y: 4, width: 4, height: 3)),
            (270, .init(x: 13.5, y: 22.5, width: 3, height: 4))
        ]
        for dpi in [72.0, 144.0, 300.0] {
            let render = SanitizedRasterRenderSettings(dpi: dpi, edgeMarginPixels: 2)
            for (rotation, bounds) in cases {
                let page = rasterPage(rotation: rotation, dpi: dpi, masks: [])
                let scale = dpi / 72
                let left = Int(floor(bounds.x * scale)) - 2
                let top = Int(floor(bounds.y * scale)) - 2
                let expected = mask(x: left, y: top, width: Int(ceil((bounds.x + bounds.width) * scale)) + 2 - left,
                    height: Int(ceil((bounds.y + bounds.height) * scale)) + 2 - top)
                #expect(try page.expectedMasks(for: [mark(.region(bounds))], render: render) == [expected])
                #expect(try page.expectedMasks(for: [mark(.quads([quad]))], render: render) == [expected])
                #expect(throws: OperationError(code: .unsupportedContent)) {
                    try RedactionMarkTarget.quads([quad, quad]).validate()
                }
            }
        }
    }

    @Test func strictWireRejectsEscapedAndNestedDuplicateMembers() throws {
        let restrictionsJSON = Data(#"{"canCopy":false,"can\u0043opy":true,"canEdit":false,"canAnnotate":false,"canFill":false,"canSign":false,"canPrint":false}"#.utf8)
        #expect(throws: OperationError(code: .unsupportedContent)) {
            try WorkerTransportCodec.decode(ProtectionUsageRestrictions.self, restrictionsJSON)
        }
        let request = OperationRequest(operationID: operationID, sessionID: .init(rawValue: UUID()),
            expectedRevisionID: revision.revisionID, command: .extractPages(range: .init(pageIDs: [pageID])), idempotencyKey: UUID())
        let bytes = try canonical(request)
        #expect(try OperationRequest.decodeStrict(from: bytes) == request)
        let json = String(decoding: bytes, as: UTF8.self)
        let nested = try #require(json.range(of: #""pageIDs":"#))
        let duplicate = Data((String(json[..<nested.lowerBound]) + #""page\u0049Ds":[] ,"# + String(json[nested.lowerBound...])).utf8)
        #expect(throws: OperationError(code: .unsupportedContent)) { try WorkerTransportCodec.decode(OperationRequest.self, duplicate) }
        #expect(throws: OperationError(code: .unsupportedContent)) { try OperationRequest.decodeStrict(from: duplicate) }
    }

    @Test func reviewFindingsRejectMismatchedMasksCollinearQuadsAndDuplicateMembers() throws {
        let collinear = PDFQuad(lowerLeft: .init(x: 4, y: 6), lowerRight: .init(x: 6, y: 8),
                                upperRight: .init(x: 10, y: 12), upperLeft: .init(x: 8, y: 10))
        #expect(throws: OperationError(code: .unsupportedContent)) {
            try RedactionMarkTarget.quads([collinear]).validate()
        }
        let disjointMask = SanitizedRasterPixelMask(x: 20, y: 12, width: 4, height: 4, edgeMarginPixels: 2, fill: .black)
        #expect(throws: OperationError(code: .unsupportedContent)) {
            try manifest(pages: [rasterPage(masks: [disjointMask])]).manifestSHA256()
        }
        let projectedMask = SanitizedRasterPixelMask(x: 4, y: 6, width: 8, height: 9, edgeMarginPixels: 2, fill: .black)
        #expect(throws: OperationError(code: .unsupportedContent)) {
            try rasterPage(masks: [projectedMask, projectedMask]).validate()
        }
        let duplicateMemberJSON = Data(#"{"canCopy":false,"canCopy":true,"canEdit":false,"canAnnotate":false,"canFill":false,"canSign":false,"canPrint":false}"#.utf8)
        #expect(throws: OperationError(code: .unsupportedContent)) {
            try WorkerTransportCodec.decode(ProtectionUsageRestrictions.self, duplicateMemberJSON)
        }
    }

    @Test func reviewRoundTwoRejectsRenderHashMismatchSkewedQuadsAndGeometricDuplicates() throws {
        let baseline = manifest()
        let digest = try baseline.manifestSHA256()
        let consent = lossConsent(digest)
        let otherHash = String(repeating: "c", count: 64)
        #expect(throws: OperationError(code: .verificationFailed)) {
            _ = try VerifiedSanitizedRasterOutput.bind(
                manifest: baseline, consent: consent, trustedDocument: trusted(baseline),
                stageReceipt: .init(contentHash: digest, byteCount: 200),
                verifierEvidence: .init(operationID: operationID, baseRevision: revision,
                    candidatePDFSHA256: digest, byteCount: 200, accountedByteCount: 200, objectCount: 5,
                    decodedPageImageSHA256s: [imageHash], coreGraphicsRenderSHA256s: [otherHash],
                    pdfKitRenderSHA256s: [imageHash]))
        }
        #expect(throws: OperationError(code: .verificationFailed)) {
            _ = try VerifiedSanitizedRasterOutput.bind(
                manifest: baseline, consent: consent, trustedDocument: trusted(baseline),
                stageReceipt: .init(contentHash: digest, byteCount: 200),
                verifierEvidence: .init(operationID: operationID, baseRevision: revision,
                    candidatePDFSHA256: digest, byteCount: 200, accountedByteCount: 200, objectCount: 5,
                    decodedPageImageSHA256s: [imageHash], coreGraphicsRenderSHA256s: [imageHash],
                    pdfKitRenderSHA256s: [otherHash]))
        }
        let diamond = PDFQuad(lowerLeft: .init(x: 8, y: 6), lowerRight: .init(x: 10, y: 8),
                              upperRight: .init(x: 8, y: 10), upperLeft: .init(x: 6, y: 8))
        #expect(throws: OperationError(code: .unsupportedContent)) {
            try RedactionMarkTarget.quads([diamond]).validate()
        }
        let q1 = PDFQuad(lowerLeft: .init(x: 7, y: 9), lowerRight: .init(x: 11, y: 9),
                         upperRight: .init(x: 11, y: 12), upperLeft: .init(x: 7, y: 12))
        let q1Rewound = PDFQuad(lowerLeft: .init(x: 11, y: 9), lowerRight: .init(x: 7, y: 9),
                                upperRight: .init(x: 7, y: 12), upperLeft: .init(x: 11, y: 12))
        #expect(throws: OperationError(code: .unsupportedContent)) {
            try RedactionMarkTarget.quads([q1, q1Rewound]).validate()
        }
        let q2 = PDFQuad(lowerLeft: .init(x: 14, y: 9), lowerRight: .init(x: 18, y: 9),
                         upperRight: .init(x: 18, y: 12), upperLeft: .init(x: 14, y: 12))
        let m1 = RedactionMark(markID: UUID(), pageID: pageID, target: .quads([q1, q2]))
        let m2 = RedactionMark(markID: UUID(), pageID: pageID, target: .quads([q2, q1]))
        #expect(throws: OperationError(code: .unsupportedContent)) {
            try RedactionPrepareCommand(revisionID: revision.revisionID, marks: [m1, m2],
                                        render: .init(dpi: 72, edgeMarginPixels: 2)).validate()
        }
        let page = rasterPage(masks: [])
        let regionAlias = RedactionMark(markID: UUID(), pageID: pageID, target: .region(.init(x: 4, y: 13.5, width: 4, height: 3)))
        let quadAlias = RedactionMark(markID: UUID(), pageID: pageID, target: .quads([q1]))
        #expect(throws: OperationError(code: .unsupportedContent)) {
            _ = try page.expectedMasks(for: [regionAlias, quadAlias], render: .init(dpi: 72, edgeMarginPixels: 2))
        }
    }

    @Test func reviewRoundThreeRejectsIntersectingSamePageQuadsWhileAdmittingAdjacentLines() throws {
        let baseQuad = PDFQuad(lowerLeft: .init(x: 7, y: 9), lowerRight: .init(x: 11, y: 9),
                               upperRight: .init(x: 11, y: 12), upperLeft: .init(x: 7, y: 12))
        let overlappingQuad = PDFQuad(lowerLeft: .init(x: 9, y: 10), lowerRight: .init(x: 15, y: 10),
                                      upperRight: .init(x: 15, y: 14), upperLeft: .init(x: 9, y: 14))
        let adjacentQuad = PDFQuad(lowerLeft: .init(x: 7, y: 12), lowerRight: .init(x: 11, y: 12),
                                   upperRight: .init(x: 11, y: 15), upperLeft: .init(x: 7, y: 15))
        #expect(throws: OperationError(code: .unsupportedContent)) {
            try RedactionMarkTarget.quads([baseQuad, overlappingQuad]).validate()
        }
        let firstMark = RedactionMark(markID: UUID(), pageID: pageID, target: .quads([baseQuad]))
        let overlappingMark = RedactionMark(markID: UUID(), pageID: pageID, target: .quads([overlappingQuad]))
        #expect(throws: OperationError(code: .unsupportedContent)) {
            try RedactionPrepareCommand(revisionID: revision.revisionID, marks: [firstMark, overlappingMark],
                                        render: .init(dpi: 72, edgeMarginPixels: 2)).validate()
        }
        let page = rasterPage(masks: [])
        let overlappingRegion = RedactionMark(markID: UUID(), pageID: pageID,
                                              target: .region(.init(x: 5, y: 14, width: 5, height: 4)))
        #expect(throws: OperationError(code: .unsupportedContent)) {
            _ = try page.expectedMasks(for: [overlappingRegion, firstMark], render: .init(dpi: 72, edgeMarginPixels: 2))
        }
        let adjacentMark = RedactionMark(markID: UUID(), pageID: pageID, target: .quads([adjacentQuad]))
        try RedactionPrepareCommand(revisionID: revision.revisionID, marks: [firstMark, adjacentMark],
                                    render: .init(dpi: 72, edgeMarginPixels: 2)).validate()
        let adjacentMasks = try page.expectedMasks(for: [firstMark, adjacentMark], render: .init(dpi: 72, edgeMarginPixels: 2))
        #expect(adjacentMasks.count == 2)
    }

    @Test func reviewRoundFourPreservesExactSharedEdgesRejectsOneULPOverlapAndCanonicalizesClampedAdjacentMasks() throws {
        let touchLower = PDFQuad(lowerLeft: .init(x: 7, y: 1.4), lowerRight: .init(x: 11, y: 1.4),
                                 upperRight: .init(x: 11, y: 5.7), upperLeft: .init(x: 7, y: 5.7))
        let touchUpper = PDFQuad(lowerLeft: .init(x: 7, y: 5.7), lowerRight: .init(x: 11, y: 5.7),
                                 upperRight: .init(x: 11, y: 9.1), upperLeft: .init(x: 7, y: 9.1))
        try RedactionMarkTarget.quads([touchLower, touchUpper]).validate()
        let touchPage = rasterPage(media: .init(x: 0, y: 0, width: 30, height: 20),
                                   crop: .init(x: 0, y: 0, width: 30, height: 20), masks: [])
        _ = try touchPage.expectedMasks(
            for: [RedactionMark(markID: UUID(), pageID: pageID, target: .quads([touchLower])),
                  RedactionMark(markID: UUID(), pageID: pageID, target: .quads([touchUpper]))],
            render: .init(dpi: 72, edgeMarginPixels: 2))

        let overlapLower = PDFQuad(lowerLeft: .init(x: 7, y: 1.1), lowerRight: .init(x: 11, y: 1.1),
                                   upperRight: .init(x: 11, y: 5.2), upperLeft: .init(x: 7, y: 5.2))
        let nearBoundary = 5.2.nextDown
        let overlapUpper = PDFQuad(lowerLeft: .init(x: 7, y: nearBoundary), lowerRight: .init(x: 11, y: nearBoundary),
                                   upperRight: .init(x: 11, y: 9.0), upperLeft: .init(x: 7, y: 9.0))
        #expect(throws: OperationError(code: .unsupportedContent)) {
            try RedactionMarkTarget.quads([overlapLower, overlapUpper]).validate()
        }
        #expect(throws: OperationError(code: .unsupportedContent)) {
            try RedactionPrepareCommand(
                revisionID: revision.revisionID,
                marks: [RedactionMark(markID: UUID(), pageID: pageID, target: .quads([overlapLower])),
                        RedactionMark(markID: UUID(), pageID: pageID, target: .quads([overlapUpper]))],
                render: .init(dpi: 72, edgeMarginPixels: 2)).validate()
        }

        let smallCrop = PDFRect(x: 0, y: 0, width: 20, height: 20)
        let smallPage = rasterPage(media: smallCrop, crop: smallCrop, masks: [])
        let line1 = PDFQuad(lowerLeft: .init(x: 4, y: 4), lowerRight: .init(x: 16, y: 4),
                            upperRight: .init(x: 16, y: 8), upperLeft: .init(x: 4, y: 8))
        let line2 = PDFQuad(lowerLeft: .init(x: 4, y: 8), lowerRight: .init(x: 16, y: 8),
                            upperRight: .init(x: 16, y: 12), upperLeft: .init(x: 4, y: 12))
        let clampedRender = SanitizedRasterRenderSettings(dpi: 72, edgeMarginPixels: 16)
        let clampedMasks = try smallPage.expectedMasks(
            for: [RedactionMark(markID: UUID(), pageID: pageID, target: .quads([line1])),
                  RedactionMark(markID: UUID(), pageID: pageID, target: .quads([line2]))],
            render: clampedRender)
        let fullPageMask = SanitizedRasterPixelMask(x: 0, y: 0, width: 20, height: 20, edgeMarginPixels: 16, fill: .black)
        #expect(clampedMasks == [fullPageMask])
        #expect(throws: OperationError(code: .unsupportedContent)) {
            try rasterPage(media: smallCrop, crop: smallCrop, masks: [fullPageMask, fullPageMask]).validate()
        }
    }

    @Test func samePagePrimitiveBudgetAppliesBeforeOverlapValidation() throws {
        let marks = (0..<257).map { index in
            let x = Double(index * 2)
            let quad = PDFQuad(lowerLeft: .init(x: x, y: 0), lowerRight: .init(x: x + 1, y: 0),
                               upperRight: .init(x: x + 1, y: 1), upperLeft: .init(x: x, y: 1))
            return quad
        }
        let first = RedactionMark(markID: UUID(), pageID: pageID, target: .quads(Array(marks.prefix(256))))
        let over = RedactionMark(markID: UUID(), pageID: pageID, target: .quads(Array(marks.suffix(1))))
        let otherPage = RedactionMark(markID: over.markID, pageID: .init(rawValue: UUID()), target: over.target)
        try prepare([first]).validate()
        try prepare([first, otherPage]).validate()
        let overlap = RedactionMark(markID: UUID(), pageID: pageID,
                                    target: .region(.init(x: 0, y: 0, width: 1, height: 1)))
        for extra in [over, overlap] {
            #expect(throws: OperationError(code: .resourceLimit)) { try prepare([first, extra]).validate() }
        }
        let invalid = RedactionMark(markID: UUID(), pageID: pageID,
                                    target: .region(.init(x: 0, y: 0, width: 0, height: 1)))
        try refusesWire(invalid, code: .unsupportedContent)
        try refusesWire(prepare([invalid]), code: .unsupportedContent)
        try refusesWire(prepare([first, invalid]), code: .resourceLimit)
        let draft = RedactionMarkDraft(sessionID: .init(rawValue: UUID()), baseRevision: revision, marks: [first, invalid])
        try refusesWire(draft, code: .resourceLimit)
        try refusesWire(manifest(marks: [first, invalid]), code: .resourceLimit)
    }

    @Test func thirtyPointPageAt300DPIHasExactly125Pixels() throws {
        let box = PDFRect(x: 0, y: 0, width: 30, height: 30)
        let render = SanitizedRasterRenderSettings(dpi: 300, edgeMarginPixels: 2)
        let exact = rasterPage(media: box, crop: box, dpi: 300, pixelWidth: 125, pixelHeight: 125)
        try manifest(render: render, pages: [exact]).validate()
        let extra = rasterPage(media: box, crop: box, dpi: 300, pixelWidth: 126, pixelHeight: 125)
        #expect(throws: OperationError(code: .unsupportedContent)) {
            try manifest(render: render, pages: [extra]).validate()
        }
    }
}

@Suite("T077 protection stage schema admission")
nonisolated struct T077ProtectionStageSchemaTests {
    @Test func admitsApplyAndRemoveProtectionPhase() throws {
        let operation = OperationRequest(operationID: UUID(), sessionID: .init(rawValue: UUID()),
            expectedRevisionID: .init(rawValue: UUID()), command: .reader(command: .describe), idempotencyKey: UUID())
        let bytes = T048SyntheticPDF.pdf([T048SyntheticPDF.a1])
        let hash = FoundationStageHostIO.hash(bytes)
        let source = WorkerSourceDescriptor(operationID: operation.operationID, sessionID: operation.sessionID,
            revision: .init(revisionID: operation.expectedRevisionID, contentHash: hash),
            identity: .init(resourceIdentifier: Data(repeating: 1, count: 16), contentHash: hash),
            byteCount: Int64(bytes.count))
        let stage = WorkerStageDescriptor(stageID: UUID(), resourceIdentifier: Data(repeating: 2, count: 16),
            byteLimit: WorkerTransportCodec.maximumStageBytes)
        let control = FoundationStageRequest(transport: .init(schemaVersion: 1, operation: operation,
            sources: [source], stage: stage), manifest: PageManifest(pageIDs: [.init(rawValue: UUID())]), phase: .readerInspect)
        let encoder = JSONEncoder()
        let controlBytes = try encoder.encode(control)
        let admittedControl = try WorkerTransportCodec.decode(FoundationStageRequest.self, controlBytes)
        try #require(admittedControl == control)
        try admittedControl.validateForWorkerExecution(hasCredential: false)
        let envelope = try #require(JSONSerialization.jsonObject(with: controlBytes) as? [String: Any])

        let restrictions = ProtectionUsageRestrictions(canCopy: false, canEdit: false, canAnnotate: false,
            canFill: false, canSign: false, canPrint: false)
        let intents: [(String, ProtectionAction)] = [("apply", .apply(restrictions)), ("remove", .remove)]
        for (name, intent) in intents {
            let protect = OperationRequest(operationID: operation.operationID, sessionID: operation.sessionID,
                expectedRevisionID: operation.expectedRevisionID,
                command: .protect(.init(revisionID: operation.expectedRevisionID, command: intent)),
                idempotencyKey: operation.idempotencyKey)
            try protect.validate()
            var wire = envelope
            var transport = try #require(wire["transport"] as? [String: Any])
            transport["operation"] = try JSONSerialization.jsonObject(with: encoder.encode(protect))
            wire["transport"] = transport
            wire["phase"] = "protection"
            let encoded = try JSONSerialization.data(withJSONObject: wire, options: .sortedKeys)
            let decoded: FoundationStageRequest
            do {
                decoded = try WorkerTransportCodec.decode(FoundationStageRequest.self, encoded)
            } catch {
                Issue.record("T077 schema-admission RED for protection \(name): \(error)")
                continue
            }
            let roundTrip = try JSONSerialization.jsonObject(with: encoder.encode(decoded))
            #expect(try JSONSerialization.data(withJSONObject: roundTrip, options: .sortedKeys) == encoded)
            #expect(decoded.transport.operation == protect)
        }
    }
}

extension T077ProtectionStageSchemaTests {
    @Test func protectionRejectsNoncanonicalOrUnboundRequests() throws {
        let request = Self.protectionRequest()
        let wire = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        let transport = try #require(wire["transport"] as? [String: Any])
        let operation = try #require(transport["operation"] as? [String: Any])
        let source = try #require((transport["sources"] as? [[String: Any]])?.first)
        let revision = try #require(source["revision"] as? [String: Any])
        let stage = try #require(transport["stage"] as? [String: Any])
        let command = try #require(operation["command"] as? [String: Any])
        let protect = try #require(command["protect"] as? [String: Any])
        let pageIDs = try #require((wire["manifest"] as? [String: Any])?["pageIDs"] as? [[String: Any]])
        let page = try #require(pageIDs.first)

        func replacing(_ object: [String: Any], _ key: String, _ value: Any) -> [String: Any] {
            object.merging([key: value]) { _, replacement in replacement }
        }
        func replacingTransport(_ key: String, _ value: Any) -> [String: Any] {
            replacing(wire, "transport", replacing(transport, key, value))
        }
        func replacingOperation(_ key: String, _ value: Any) -> [String: Any] {
            replacingTransport("operation", replacing(operation, key, value))
        }
        func replacingCommand(_ value: [String: Any]) -> [String: Any] {
            replacingOperation("command", ["protect": value])
        }

        let wrongID = UUID().uuidString
        let oversizedPages = (0..<1_001).map { _ in ["rawValue": UUID().uuidString] }
        let variants: [(String, [String: Any])] = [
            ("object phase", replacing(wire, "phase", ["protection": [:] as [String: Any]])),
            ("other phase", replacing(wire, "phase", "readerInspect")),
            ("reader carrier", replacingOperation("command", ["reader": ["command": ["describe": [:] as [String: Any]]]])),
            ("multiple command groups", replacingOperation("command", replacing(command, "reader",
                ["command": ["describe": [:] as [String: Any]]]))),
            ("empty unrelated sideband", replacing(wire, "readerBookmarks", [String]())),
            ("null sideband", replacing(wire, "consent", NSNull())),
            ("credential field", replacing(wire, "credential", true)),
            ("no source", replacingTransport("sources", [[String: Any]]())),
            ("multiple sources", replacingTransport("sources", [source, source])),
            ("wrong source operation", replacingTransport("sources", [replacing(source, "operationID", wrongID)])),
            ("wrong source session", replacingTransport("sources", [replacing(source, "sessionID", ["rawValue": wrongID])])),
            ("wrong source revision", replacingTransport("sources", [
                replacing(source, "revision", replacing(revision, "revisionID", ["rawValue": wrongID]))
            ])),
            ("wrong source hash", replacingTransport("sources", [
                replacing(source, "revision", replacing(revision, "contentHash", String(repeating: "b", count: 64)))
            ])),
            ("wrong intent revision", replacingCommand(replacing(protect, "revisionID", ["rawValue": wrongID]))),
            ("empty additional sources field", replacingOperation("additionalSources", [[String: Any]]())),
            ("invalid remove payload", replacingCommand(replacing(protect, "command", ["remove": ["authenticatedRole": "owner"]]))),
            ("credential in intent", replacingCommand(replacing(protect, "ownerPassword", true))),
            ("coerced policy Boolean", replacingCommand(replacing(protect, "command", ["apply": [
                "canCopy": "false", "canEdit": false, "canAnnotate": false, "canFill": false, "canSign": false, "canPrint": false
            ] as [String: Any]]))),
            ("empty manifest", replacing(wire, "manifest", ["pageIDs": [[String: Any]]()])),
            ("duplicate pages", replacing(wire, "manifest", ["pageIDs": [page, page]])),
            ("oversized manifest", replacing(wire, "manifest", ["pageIDs": oversizedPages])),
            ("correlation-only stage", replacingTransport("stage", replacing(
                replacing(stage, "resourceIdentifier", ""), "byteLimit", 0))),
            ("source alias", replacingTransport("stage", replacing(stage, "resourceIdentifier",
                request.transport.sources[0].identity.resourceIdentifier.base64EncodedString()))),
            ("coerced stage limit", replacingTransport("stage", replacing(stage, "byteLimit", "1024")))
        ]
        _ = try WorkerTransportCodec.decode(FoundationStageRequest.self, JSONEncoder().encode(request))
        for (name, variant) in variants {
            let bytes = try JSONSerialization.data(withJSONObject: variant)
            #expect(throws: OperationError.self, "\(name)") {
                try WorkerTransportCodec.decode(FoundationStageRequest.self, bytes)
            }
        }
    }

    @MainActor @Test func admittedProtectionStillRefusesDirectExecution() async throws {
        let request = Self.protectionRequest()
        let bytes = try JSONEncoder().encode(request)
        let decoded = try WorkerTransportCodec.decode(FoundationStageRequest.self, bytes)
        let transportBytes = try JSONEncoder().encode(decoded.transport)
        let refusal = OperationError(code: .unsupportedContent)
        #expect(throws: refusal) { try decoded.validate() }
        #expect(throws: refusal) { try decoded.validateForExecution() }
        #expect(throws: refusal) { try decoded.validateForWorkerExecution(hasCredential: false) }
        #expect(throws: refusal) { try decoded.validateForWorkerExecution(hasCredential: true) }
        #expect(throws: refusal) { try WorkerTransportCodec.validate(decoded.transport) }
        #expect(throws: refusal) { try WorkerTransportCodec.decodeRequest(transportBytes) }
        let client = DocumentWorkerClient()
        defer { client.close() }
        await #expect(throws: refusal) {
            try await client.execute(decoded, credential: nil, sources: [], stages: [])
        }
    }

    @MainActor @Test func typedApplyLeavesGenericExecutionClosed() async throws {
        let restrictions = ProtectionUsageRestrictions(canCopy: true, canEdit: false, canAnnotate: false,
            canFill: false, canSign: false, canPrint: false)
        let request = Self.protectionRequest(action: .apply(restrictions))
        #expect(try request.protectionApplyRestrictions() == restrictions)
        #expect(throws: OperationError(code: .unsupportedContent)) {
            try Self.protectionRequest().protectionApplyRestrictions()
        }
        let refusal = OperationError(code: .unsupportedContent)
        #expect(throws: refusal) { try request.validate() }
        #expect(throws: refusal) { try request.validateForExecution() }
        #expect(throws: refusal) { try request.validateForWorkerExecution(hasCredential: true) }
        #expect(throws: refusal) { try WorkerTransportCodec.validate(request.transport) }
        let client = DocumentWorkerClient()
        defer { client.close() }
        let credential = try EphemeralPDFCredential(password: "test-only-legacy")
        await #expect(throws: refusal) {
            try await client.execute(request, credential: credential, sources: [], stages: [])
        }
        await #expect(throws: refusal) {
            try await client.execute(request.transport, sources: [], stages: [])
        }
    }

    @Test func applyAuthorizationRequiresExactPlainUnsignedEditableSource() throws {
        let request = Self.protectionRequest(action: .apply(.init(canCopy: true, canEdit: false, canAnnotate: false,
            canFill: false, canSign: false, canPrint: false)))
        let source = request.transport.sources[0]
        let swapped = Self.protectionRequest().transport.sources[0]
        func authorize(_ signatures: CertificateSignaturePresence, bound: WorkerSourceDescriptor? = nil,
                       encrypted: Bool = false, editable: Bool = true) throws {
            let permissions = PermissionSnapshot(encrypted: encrypted, locked: false, authenticatedRole: .owner,
                canCopy: true, canEdit: editable, canAnnotate: true, canFill: true, canSign: true, canPrint: true)
            try PermissionAuthorizer.authorizeProtectionApply(request: request.transport.operation,
                source: source, inspection: .init(source: bound ?? source, permissions: permissions, certificateSignatures: signatures))
        }
        try authorize(.absent)
        #expect(throws: OperationError(code: .fidelityRequiresReview)) { try authorize(.present) }
        #expect(throws: OperationError(code: .verificationFailed)) { try authorize(.unknown) }
        #expect(throws: OperationError(code: .verificationFailed)) { try authorize(.absent, bound: swapped) }
        #expect(throws: OperationError(code: .unsupportedContent)) { try authorize(.absent, encrypted: true) }
        #expect(throws: OperationError(code: .permissionDenied)) { try authorize(.absent, editable: false) }
    }

    private static func protectionRequest(action: ProtectionAction = .remove) -> FoundationStageRequest {
        let revision = RevisionID(rawValue: UUID())
        let operation = OperationRequest(operationID: UUID(), sessionID: .init(rawValue: UUID()),
            expectedRevisionID: revision, command: .protect(.init(revisionID: revision, command: action)), idempotencyKey: UUID())
        let hash = String(repeating: "a", count: 64)
        let source = WorkerSourceDescriptor(operationID: operation.operationID, sessionID: operation.sessionID,
            revision: .init(revisionID: revision, contentHash: hash),
            identity: .init(resourceIdentifier: Data(repeating: 1, count: 16), contentHash: hash), byteCount: 1)
        let stage = WorkerStageDescriptor(stageID: UUID(), resourceIdentifier: Data(repeating: 2, count: 16), byteLimit: 1024)
        return FoundationStageRequest(transport: .init(schemaVersion: 1, operation: operation, sources: [source], stage: stage),
            manifest: .init(pageIDs: [.init(rawValue: UUID())]), phase: .protection)
    }
}

@Suite("T077 live protection refusals")
nonisolated struct T077ProtectionRefusalTests {
    @MainActor @Test func refusesApplyWithoutPasswordAndRemovalAsUser() async throws {
        let root = try physicalTestTemporaryDirectory().appendingPathComponent("T077-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = root.appendingPathComponent("private")
        let copy = root.appendingPathComponent("new.pdf")
        let output = FileAccessSelection(id: UUID(), selectedURL: copy, role: .outputWrite)
        let reader = try ReaderDocumentService(store: SessionStore(rootURL: workspace), workspaceURL: workspace,
                                               client: DocumentWorkerClient())
        do {
            let plainURL = root.appendingPathComponent("plain.pdf")
            let plainBytes = T048SyntheticPDF.pdf(T048SyntheticPDF.a)
            try plainBytes.write(to: plainURL, options: .withoutOverwriting)
            let plain = try await reader.open(.init(id: UUID(), selectedURL: plainURL, role: .sourceRead))
            try #require(!plain.permissionSnapshot.encrypted)
            try #require(plain.permissionSnapshot.canEdit)
            let restrictions = ProtectionUsageRestrictions(canCopy: false, canEdit: false, canAnnotate: false,
                canFill: false, canSign: false, canPrint: false)
            try await assertRefusal(.apply(restrictions), code: .passwordRequired, session: plain,
                                    source: plainURL, bytes: plainBytes, output: output, reader: reader)

            let encryptedURL = root.appendingPathComponent("encrypted.pdf")
            let encryptedBytes = try await Task.detached {
                try NativeExecutionLane.queue.sync { try autoreleasepool { try Self.encryptedFixture() } }
            }.value
            try encryptedBytes.write(to: encryptedURL, options: .withoutOverwriting)
            let encrypted = try await reader.open(.init(id: UUID(), selectedURL: encryptedURL, role: .sourceRead),
                credential: EphemeralPDFCredential(password: "fixture-user"))
            try #require(encrypted.permissionSnapshot.encrypted)
            try #require(!encrypted.permissionSnapshot.locked)
            try #require(encrypted.permissionSnapshot.authenticatedRole == .user)
            try await assertRefusal(.remove, code: .permissionDenied, session: encrypted,
                                    source: encryptedURL, bytes: encryptedBytes, output: output, reader: reader)
        } catch {
            let _: Void? = try? await reader.finish()
            throw error
        }
        try await reader.finish()
    }

    @MainActor private func assertRefusal(_ action: ProtectionAction, code: OperationErrorCode, session: DocumentSession,
        source: URL, bytes: Data, output: FileAccessSelection, reader: ReaderDocumentService) async throws {
        let revision = try #require(session.currentRevisionID)
        let destination = try #require(output.selectedOutputURL)
        let request = OperationRequest(operationID: UUID(), sessionID: session.sessionID, expectedRevisionID: revision,
            command: .protect(.init(revisionID: revision, command: action)), idempotencyKey: UUID())
        try request.validate()
        do {
            _ = try await reader.perform(request, input: .save(output))
            Issue.record("Protect.run unexpectedly succeeded")
        } catch {
            #expect(error as? OperationError == OperationError(code: code))
        }

        let after = try await reader.snapshot(session: session.sessionID)
        #expect(after == session)
        #expect(try Data(contentsOf: source) == bytes)
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        #expect(reader.publicationRequiringInspection == nil)
    }

    private static func encryptedFixture() throws -> Data {
        // Match the content-only, no-outline recipe in the authenticated reader bootstrap test.
        let program = "0 0 0 rg 40 60 80 100 re f\n"
        let objects = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Count 1 /Kids [3 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /CropBox [10 20 290 380] /Rotate 90 /Resources << >> /Contents 4 0 R >>",
            "<< /Length \(program.utf8.count) >>\nstream\n" + program + "endstream"]
        var bytes = Data("%PDF-1.4\n".utf8)
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(bytes.count)
            bytes.append(Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8))
        }
        let xref = bytes.count
        bytes.append(Data("xref\n0 5\n0000000000 65535 f \n".utf8))
        for offset in offsets {
            bytes.append(Data(String(format: "%010d 00000 n \n", offset).utf8))
        }
        bytes.append(Data("trailer\n<< /Size 5 /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        let document = try #require(PDFDocument(data: bytes))
        return try #require(document.dataRepresentation(options: [
            PDFDocumentWriteOption.ownerPasswordOption: "fixture-owner",
            PDFDocumentWriteOption.userPasswordOption: "fixture-user",
            PDFDocumentWriteOption.accessPermissionsOption: NSNumber(value: 16)
        ]))
    }
}

@Suite("T078 production raster redaction wire admission")
nonisolated struct RasterRedactionWireTests {
    @Test func dedicatedRequestsRefuseMalformedSidebandsAndGenericDispatch() throws {
        let fixture = try Fixture()
        let prepare = fixture.prepare
        let data = try JSONEncoder().encode(prepare)
        let wire = try object(prepare)
        #expect(try WorkerTransportCodec.decode(FoundationStageRequest.self, data) == prepare)
        #expect(!prepare.requiresStage)
        #expect(throws: OperationError(code: .unsupportedContent)) { try prepare.requireImplementedPhase() }
        #expect(throws: OperationError(code: .unsupportedContent)) { try prepare.validate() }
        let legacy = try JSONEncoder().encode(prepare.transport)
        #expect(throws: OperationError(code: .unsupportedContent)) { try WorkerTransportCodec.decodeRequest(legacy) }

        for (key, value) in [("unknown", true as Any), ("redactionManifest", NSNull()),
                             ("redactionManifest", try object(fixture.manifest)), ("t101OCRReaderPass", false)] {
            var malformed = wire
            malformed[key] = value
            let bytes = try JSONSerialization.data(withJSONObject: malformed)
            #expect(throws: OperationError(code: .unsupportedContent)) {
                try WorkerTransportCodec.decode(FoundationStageRequest.self, bytes)
            }
        }

        var apply = fixture.apply
        let valid = try JSONEncoder().encode(apply)
        #expect(try WorkerTransportCodec.decode(FoundationStageRequest.self, valid) == apply)
        #expect(apply.requiresStage)
        apply.redactionManifest = nil
        let missingManifest = try JSONEncoder().encode(apply)
        #expect(throws: OperationError(code: .unsupportedContent)) {
            try WorkerTransportCodec.decode(FoundationStageRequest.self, missingManifest)
        }
    }

    @Test func replyFieldsAreStrictAndPhaseSpecific() throws {
        let fixture = try Fixture()
        let prepare = fixture.prepare
        var reply = fixture.reply(for: prepare, stage: nil)
        reply.redactionManifest = fixture.manifest
        let valid = try JSONEncoder().encode(reply)
        #expect(try FoundationStageReply.decode(valid, for: prepare) == reply)
        let wire = try object(reply)
        for key in ["unknown", "redactionManifest", "redactionEvidence"] {
            var malformed = wire
            malformed[key] = NSNull()
            let bytes = try JSONSerialization.data(withJSONObject: malformed)
            #expect(throws: OperationError(code: .unsupportedContent)) { try FoundationStageReply.decode(bytes, for: prepare) }
        }

        let apply = fixture.apply
        let hash = fixture.manifest.pages[0].outputImageSHA256
        let receipt = WorkerStageReceipt(contentHash: hash, byteCount: 100)
        var applied = fixture.reply(for: apply, stage: receipt)
        applied.redactionEvidence = TrustedSanitizedRasterVerifierEvidence(operationID: fixture.manifest.operationID,
            baseRevision: fixture.manifest.baseRevision, candidatePDFSHA256: hash, byteCount: 100,
            accountedByteCount: 100, objectCount: 5, decodedPageImageSHA256s: [hash],
            coreGraphicsRenderSHA256s: [hash], pdfKitRenderSHA256s: [hash])
        let applyBytes = try JSONEncoder().encode(applied)
        #expect(try FoundationStageReply.decode(applyBytes, for: apply) == applied)

        var malformed = try object(applied)
        var evidence = try #require(malformed["redactionEvidence"] as? [String: Any])
        evidence["extra"] = true
        malformed["redactionEvidence"] = evidence
        let extraEvidenceKey = try JSONSerialization.data(withJSONObject: malformed)
        #expect(throws: OperationError(code: .unsupportedContent)) { try FoundationStageReply.decode(extraEvidenceKey, for: apply) }
        reply.redactionEvidence = applied.redactionEvidence
        #expect(throws: OperationError(code: .verificationFailed)) { try reply.validate(for: prepare) }
        applied.redactionManifest = fixture.manifest
        #expect(throws: OperationError(code: .verificationFailed)) { try applied.validate(for: apply) }

        let other = fixture.other
        var unrelated = fixture.reply(for: other, stage: nil)
        unrelated.redactionManifest = fixture.manifest
        #expect(throws: OperationError(code: .verificationFailed)) { try unrelated.validate(for: other) }
        unrelated.redactionManifest = nil
        unrelated.redactionEvidence = applied.redactionEvidence
        #expect(throws: OperationError(code: .verificationFailed)) { try unrelated.validate(for: other) }
    }

    private func object<T: Encodable>(_ value: T) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
    }

    private nonisolated struct Fixture {
        let prepare: FoundationStageRequest
        let apply: FoundationStageRequest
        let other: FoundationStageRequest
        let manifest: SanitizedRasterManifest

        init() throws {
            let session = SessionID(rawValue: UUID())
            let revision = RevisionBinding(revisionID: RevisionID(rawValue: UUID()),
                contentHash: String(repeating: "a", count: 64))
            let page = PageID(rawValue: UUID())
            let hash = String(repeating: "b", count: 64)
            let mark = RedactionMark(markID: UUID(), pageID: page, target: .region(.init(x: 2, y: 2, width: 3, height: 3)))
            let render = SanitizedRasterRenderSettings(dpi: 72, edgeMarginPixels: 1)
            func makeRequest(_ command: DocumentCommand, phase: FoundationStagePhase,
                             stage: WorkerStageDescriptor) -> FoundationStageRequest {
                let operation = OperationRequest(operationID: UUID(), sessionID: session,
                    expectedRevisionID: revision.revisionID, command: command, idempotencyKey: UUID())
                let source = WorkerSourceDescriptor(operationID: operation.operationID, sessionID: session,
                    revision: revision, identity: SourceIdentity(resourceIdentifier: Data(repeating: 1, count: 16),
                        contentHash: revision.contentHash), byteCount: 100)
                return FoundationStageRequest(transport: WorkerTransportRequest(schemaVersion: 1, operation: operation,
                    sources: [source], stage: stage), manifest: PageManifest(pageIDs: [page]), phase: phase)
            }
            prepare = makeRequest(.redact(command: .prepare(.init(revisionID: revision.revisionID, marks: [mark], render: render))),
                phase: .rasterRedaction, stage: .readOnlyCorrelation(UUID()))
            let box = PDFRect(x: 0, y: 0, width: 20, height: 20)
            manifest = SanitizedRasterManifest(schemaVersion: 1, operationID: prepare.transport.operation.operationID,
                baseRevision: revision, marks: [mark], render: render, pages: [
                    .init(pageID: page, sourceGeometry: .init(mediaBox: box, cropBox: box, rotationDegrees: 0),
                        outputWidthPoints: 20, outputHeightPoints: 20, pixelWidth: 20, pixelHeight: 20,
                        masks: [.init(x: 1, y: 1, width: 5, height: 5, edgeMarginPixels: 1, fill: .black)],
                        outputImageSHA256: hash)
                ], allowedOutputObjectClasses: SanitizedPDFObjectClass.imageOnlyAllowlist,
                disclosedLosses: RedactionLoss.allCases, originalsAndBackupsRemainUnsanitized: true)
            let digest = try manifest.manifestSHA256()
            let consent = RedactionLossConsent(manifestSHA256: digest, acknowledgedLosses: RedactionLoss.allCases,
                originalsAndBackupsRemainUnsanitized: true)
            var applied = makeRequest(.redact(command: .apply(.init(revisionID: revision.revisionID,
                manifestSHA256: digest, consent: consent))), phase: .rasterRedaction,
                stage: WorkerStageDescriptor(stageID: UUID(), resourceIdentifier: Data(repeating: 2, count: 16), byteLimit: 1_024))
            applied.redactionManifest = manifest
            apply = applied
            other = makeRequest(.reader(command: .describe), phase: .readerInspect,
                stage: WorkerStageDescriptor(stageID: UUID(), resourceIdentifier: Data(repeating: 2, count: 16), byteLimit: 1_024))
        }

        func reply(for request: FoundationStageRequest, stage: WorkerStageReceipt?) -> FoundationStageReply {
            let operation = request.transport.operation
            let stageID = request.transport.stage.stageID
            let count = request.requiresStage ? 2 : 1
            let inspection = FoundationStageInspection(source: request.transport.sources[0],
                permissions: PermissionSnapshot(encrypted: false, locked: false, authenticatedRole: .owner,
                    canCopy: true, canEdit: true, canAnnotate: true, canFill: true, canSign: true, canPrint: true),
                securityRevision: -1, authoredPermissions: 0, signatureCount: 0, certificationPermissions: [], pageCount: 1)
            return FoundationStageReply(operationID: operation.operationID, sessionID: operation.sessionID,
                revision: request.replyCorrelation, stageID: stageID, inspection: inspection, stage: stage, error: nil,
                cleanup: .init(operationID: operation.operationID, stageID: stageID, received: count, closed: count))
        }
    }
}

@Suite("T079 metadata-only stage wire admission")
nonisolated struct MetadataSanitizationWireTests {
    @Test func dedicatedPhaseRefusesGenericTransportAndSidebands() throws {
        let request = Self.request()
        let bytes = try JSONEncoder().encode(request)
        #expect(try WorkerTransportCodec.decode(FoundationStageRequest.self, bytes) == request)
        #expect(throws: OperationError(code: .unsupportedContent)) { try request.validateForExecution() }
        #expect(throws: OperationError(code: .unsupportedContent)) {
            try WorkerTransportCodec.decodeRequest(JSONEncoder().encode(request.transport))
        }
        let encoded = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        for (key, value) in [("t101OCRReaderPass", false as Any), ("consent", NSNull()), ("phase", "roundTrip")] {
            var bad = encoded
            bad[key] = value
            #expect(throws: OperationError(code: .unsupportedContent)) {
                try WorkerTransportCodec.decode(FoundationStageRequest.self, JSONSerialization.data(withJSONObject: bad))
            }
        }
        let unsupported = Self.request(classes: [.metadata, .hiddenText])
        #expect(throws: OperationError(code: .unsupportedContent)) { try unsupported.validateMetadataSanitization() }
        let mismatch = Self.request(consentClasses: [.hiddenText])
        #expect(throws: OperationError(code: .fidelityRequiresReview)) { try mismatch.validateMetadataSanitization() }
    }

    @Test func scopeCannotMoveAcrossStageHashIdentityRevisionOrPhase() throws {
        let request = Self.request()
        let operation = request.transport.operation
        let source = try #require(request.transport.sources.first)
        let receipt = WorkerStageReceipt(contentHash: String(repeating: "b", count: 64), byteCount: 100)
        let rights = PermissionSnapshot(encrypted: false, locked: false, authenticatedRole: .owner,
            canCopy: true, canEdit: true, canAnnotate: true, canFill: true, canSign: true, canPrint: true)
        let inspection = FoundationStageInspection(source: source, permissions: rights, securityRevision: -1,
            authoredPermissions: 0, signatureCount: 0, certificationPermissions: [], pageCount: 1)
        let cleanup = FoundationStageCleanup(operationID: operation.operationID, stageID: request.transport.stage.stageID,
            received: 2, closed: 2)
        var reply = FoundationStageReply(operationID: operation.operationID, sessionID: operation.sessionID,
            revision: source.revision, stageID: request.transport.stage.stageID, inspection: inspection,
            stage: receipt, error: nil, cleanup: cleanup)
        #expect(throws: OperationError(code: .verificationFailed)) { try reply.validate(for: request) }
        reply.metadataSanitization = .init(request: request, receipt: receipt)
        let bytes = try JSONEncoder().encode(reply)
        #expect(try FoundationStageReply.decode(bytes, for: request) == reply)

        let encoded = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let binding = try #require(encoded["metadataSanitization"] as? [String: Any])
        for (container, key, value) in [
            ("receipt", "contentHash", String(repeating: "c", count: 64)),
            ("descriptor", "resourceIdentifier", Data(repeating: 7, count: 16).base64EncodedString()),
            ("descriptor", "stageID", UUID().uuidString),
            ("scope", "operationID", UUID().uuidString)
        ] {
            var badReply = encoded
            var badBinding = binding
            var fields = try #require(binding[container] as? [String: Any])
            fields[key] = value
            badBinding[container] = fields
            badReply["metadataSanitization"] = badBinding
            #expect(throws: OperationError(code: .verificationFailed)) {
                try FoundationStageReply.decode(JSONSerialization.data(withJSONObject: badReply), for: request)
            }
        }
        var badReply = encoded
        var badBinding = binding
        var scope = try #require(binding["scope"] as? [String: Any])
        var revision = try #require(scope["baseRevision"] as? [String: Any])
        revision["contentHash"] = String(repeating: "d", count: 64)
        scope["baseRevision"] = revision
        badBinding["scope"] = scope
        badReply["metadataSanitization"] = badBinding
        #expect(throws: OperationError(code: .verificationFailed)) {
            try FoundationStageReply.decode(JSONSerialization.data(withJSONObject: badReply), for: request)
        }
        let describe = OperationRequest(operationID: operation.operationID, sessionID: operation.sessionID,
            expectedRevisionID: operation.expectedRevisionID, command: .foundationRoundTrip(regenerating:
                OrderedPageRange(pageIDs: request.manifest.pageIDs)), idempotencyKey: operation.idempotencyKey)
        let other = FoundationStageRequest(transport: .init(schemaVersion: 1, operation: describe,
            sources: [source], stage: request.transport.stage), manifest: request.manifest, phase: .inspect)
        var unrelated = FoundationStageReply(operationID: operation.operationID, sessionID: operation.sessionID,
            revision: source.revision, stageID: request.transport.stage.stageID, inspection: inspection,
            stage: nil, error: nil, cleanup: .init(operationID: operation.operationID,
                stageID: request.transport.stage.stageID, received: 1, closed: 1))
        unrelated.metadataSanitization = reply.metadataSanitization
        #expect(throws: OperationError(code: .verificationFailed)) { try unrelated.validate(for: other) }
        let signed = PermissionInspection(source: source, permissions: rights, certificateSignatures: .present)
        #expect(throws: OperationError(code: .fidelityRequiresReview)) {
            try PermissionAuthorizer.authorizeMetadataSanitization(request: operation, source: source, inspection: signed)
        }
        let unknown = PermissionInspection(source: source, permissions: rights, certificateSignatures: .unknown)
        #expect(throws: OperationError(code: .verificationFailed)) {
            try PermissionAuthorizer.authorizeMetadataSanitization(request: operation, source: source, inspection: unknown)
        }
    }

    private static func request(classes: [SanitizationDataClass] = [.metadata],
                                consentClasses: [SanitizationDataClass]? = nil) -> FoundationStageRequest {
        let session = SessionID(rawValue: UUID())
        let revision = RevisionBinding(revisionID: RevisionID(rawValue: UUID()), contentHash: String(repeating: "a", count: 64))
        let consent = SanitizationConsent(revisionID: revision.revisionID,
            classes: consentClasses ?? classes, acknowledgesIrreversibility: true)
        let operation = OperationRequest(operationID: UUID(), sessionID: session, expectedRevisionID: revision.revisionID,
            command: .sanitize(.init(revisionID: revision.revisionID, classes: classes, consent: consent)),
            idempotencyKey: UUID())
        let source = WorkerSourceDescriptor(operationID: operation.operationID, sessionID: session, revision: revision,
            identity: SourceIdentity(resourceIdentifier: Data(repeating: 1, count: 16), contentHash: revision.contentHash),
            byteCount: 120)
        let descriptor = WorkerStageDescriptor(stageID: UUID(), resourceIdentifier: Data(repeating: 2, count: 16),
            byteLimit: FoundationMetadataResult.byteLimit)
        return FoundationStageRequest(transport: WorkerTransportRequest(schemaVersion: 1, operation: operation,
            sources: [source], stage: descriptor), manifest: PageManifest(pageIDs: [.init(rawValue: UUID())]),
            phase: .metadataSanitization)
    }
}
