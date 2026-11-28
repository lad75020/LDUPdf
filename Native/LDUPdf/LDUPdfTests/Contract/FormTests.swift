import CoreGraphics
import CryptoKit
import Foundation
import PDFKit
import Testing
import XCTest
@testable import LDUPdf

@Suite("T068 existing AcroForm contracts")
nonisolated struct FormTests {
    @Test func fixtureInventoryAndCurrentEnvelopeArePositiveControls() throws {
        _ = try T068Wire.control()
        let bytes = T068Fixture.make(.plain)
        let pdf = try #require(PDFDocument(data: bytes))
        #expect(pdf.pageCount == 2)
        let first = try #require(pdf.page(at: 0))
        #expect(first.annotations.contains { $0.widgetFieldType == .text && $0.widgetStringValue == "Before" })
        #expect(first.annotations.contains { $0.widgetFieldType == .signature && $0.bounds == CGRect(x: 30, y: 70, width: 120, height: 24) })
        let raw = try T068PDF(bytes)
        let fields = try raw.fields()
        #expect(Set(fields.keys) == ["person.name", "office.name", "accepted", "contact", "topics", "region", "initials"])
        #expect(T068PDF.integer(try #require(fields["person.name"]), "Ff") == 2)
        #expect(T068PDF.integer(try #require(fields["office.name"]), "Ff") == 1)
        let radio = try #require(fields["contact"])
        #expect(T068PDF.integer(radio, "Ff") == 32768)
        #expect(T068PDF.name(radio, "V") == "Email")
        let kids = try T068PDF.dictionaries(try #require(T068PDF.array(radio, "Kids")))
        #expect(kids.count == 2)
        for (widget, state) in zip(kids, ["Email", "Phone"]) {
            #expect(T068PDF.dictionary(widget, "Parent") == radio)
            let appearance = try #require(T068PDF.dictionary(widget, "AP"))
            let states = try #require(T068PDF.dictionary(appearance, "N"))
            #expect(T068PDF.stream(states, state) != nil)
            #expect(T068PDF.stream(states, "Off") != nil)
        }
        let list = try #require(fields["topics"]), combo = try #require(fields["region"])
        #expect(T068PDF.integer(list, "Ff") == 2097152)
        #expect(T068PDF.integer(combo, "Ff") == 131072)
        #expect(try T068PDF.options(list) == [["design", "Design"], ["qa", "Quality"]])
        #expect(try T068PDF.options(combo) == [["north", "North"], ["south", "South"]])
        let signatureField = try #require(fields["initials"])
        #expect(T068PDF.name(signatureField, "FT") == "Sig")
        #expect((T068PDF.integer(signatureField, "Ff") ?? 0) & 1 == 0)
        #expect(T068PDF.object(signatureField, "V") == nil)
        for page in 1...2 {
            let expected = T068Fixture.widgets.filter { $0.page == page }
            let actual = try raw.annotations(page).filter { T068PDF.name($0, "Subtype") == "Widget" }
            #expect(actual.count == expected.count)
            for item in expected {
                let widget = try #require(actual.first { T068PDF.text($0, "NM") == item.id })
                #expect(try T068PDF.rectangle(widget) == item.rect)
                #expect(try T068PDF.appearance(widget) != nil)
            }
        }
        let square = try #require(try raw.annotations(1).first { T068PDF.text($0, "NM") == T068Fixture.squareID })
        #expect(T068PDF.name(square, "Subtype") == "Square")
        #expect(try T068PDF.rectangle(square) == T068Fixture.squareRect)
        #expect(try T068PDF.appearance(square) != nil)
    }

    @Test func inventoryIsARevisionBoundExistingFieldsQuery() throws {
        try T068Wire.admit(T068Wire.forms("inventory", [:]))
    }

    @Test(arguments: ["text", "checkbox", "radio", "list", "combo", "signature"])
    func typedExistingValueChangesRequestRegeneration(kind: String) throws {
        let field: String, value: Any
        switch kind {
        case "text": (field, value) = ("person.name", "After")
        case "checkbox": (field, value) = ("accepted", "Approved")
        case "radio": (field, value) = ("contact", "Phone")
        case "list": (field, value) = ("topics", ["design", "qa"])
        case "combo": (field, value) = ("region", "south")
        default: (field, value) = ("initials", T068Wire.uuid(15).uuidString)
        }
        try T068Wire.admit(T068Wire.set(field, kind, value))
    }

    @Test func wrongValueTypeCannotPassTypedAdmission() throws {
        try T068Wire.admit(T068Wire.set("topics", "list", ["design"]))
        try T068Wire.refuse(T068Wire.set("topics", "list", true), "wrong value type")
    }

    @Test(arguments: ["unknownOption", "readOnly", "fillRestricted"])
    func semanticRefusalInputsRemainTypedIntents(reason: String) throws {
        let raw = try T068PDF(T068Fixture.make(reason == "fillRestricted" ? .restricted : .plain))
        let fields = try raw.fields()
        switch reason {
        case "unknownOption":
            let choice = try #require(fields["region"])
            let options = try T068PDF.options(choice)
            #expect(!options.contains { $0.first == "outside" })
            try T068Wire.admit(T068Wire.set("region", "combo", "outside"))
        case "readOnly":
            #expect(T068PDF.integer(try #require(fields["office.name"]), "Ff") == 1)
            try T068Wire.admit(T068Wire.set("office.name", "text", "Not allowed"))
        default:
            let catalog = try #require(raw.document.catalog)
            let perms = try #require(T068PDF.dictionary(catalog, "Perms"))
            let signature = try #require(T068PDF.dictionary(perms, "DocMDP"))
            let references = try T068PDF.dictionaries(try #require(T068PDF.array(signature, "Reference")))
            let transform = try #require(references.first)
            #expect(T068PDF.name(transform, "TransformMethod") == "DocMDP")
            #expect(T068PDF.integer(try #require(T068PDF.dictionary(transform, "TransformParams")), "P") == 1)
            try T068Wire.admit(T068Wire.set("person.name", "text", "Not allowed"))
        }
    }

    @Test(arguments: [T068Fixture.Kind.xfa, .script, .action])
    func prohibitedDocumentFeatureIsPresentBeforeInventoryAdmission(kind: T068Fixture.Kind) throws {
        try checkProhibitedFixture(kind)
        try T068Wire.admit(T068Wire.forms("inventory", [:]))
    }

    @Test(arguments: [T068Fixture.Kind.xfa, .script, .action])
    func prohibitedFixturesHaveOnlyTheirNamedFeature(kind: T068Fixture.Kind) throws {
        try checkProhibitedFixture(kind)
    }

    private func checkProhibitedFixture(_ kind: T068Fixture.Kind) throws {
        let raw = try T068PDF(T068Fixture.make(kind))
        let plain = try T068PDF(T068Fixture.make(.plain))
        let catalog = try #require(raw.document.catalog)
        let form = try #require(T068PDF.dictionary(catalog, "AcroForm"))
        #expect(raw.document.numberOfPages == 2)
        #expect(try Set(raw.fields().keys) == Set(plain.fields().keys))
        switch kind {
        case .xfa:
            #expect(T068PDF.stream(form, "XFA") != nil)
            #expect(T068PDF.object(catalog, "OpenAction") == nil)
        case .script, .action:
            #expect(T068PDF.object(form, "XFA") == nil)
            let action = try #require(T068PDF.dictionary(catalog, "OpenAction"))
            #expect(T068PDF.object(action, "Next") == nil)
            if kind == .script {
                #expect(T068PDF.name(action, "S") == "JavaScript")
                #expect(T068PDF.text(action, "JS") == "app.alert(\"T068_SCRIPT_SENTINEL\");")
            } else {
                #expect(T068PDF.name(action, "S") == "Named")
                #expect(T068PDF.name(action, "N") == "NextPage")
            }
        default:
            Issue.record("Unexpected prohibited fixture: \(kind.rawValue)")
        }
    }

    @Test func currentPermissionsCannotBeBypassedByOwnerOrVisualIntent() throws {
        for role in [AuthenticatedRole.user, .owner] {
            try T068Wire.expectError(.permissionDenied) { try T068Wire.permissions(fill: false, role: role).authorize(.fill) }
        }
        try T068Wire.permissions(fill: true).authorize(.fill)
        let placed = try VisualSignatureValue(mark: T068Wire.mark("drawn")).placedStrokes(in: T068Wire.bounds)
        #expect(placed.count == 1)
        #expect(placed.first?.count == 3)
        for point in placed.joined() {
            let insideX = point.x > 30 && point.x < 150
            let insideY = point.y > 70 && point.y < 94
            #expect(insideX && insideY)
        }
    }

    @Test(arguments: ["typed", "drawn"])
    func visualMarkPlacementIsNotCertificateSigning(kind: String) throws {
        let mark = try VisualSignatureValue(mark: T068Wire.mark(kind))
        try T068Wire.admit(T068Wire.forms("placeVisualSignature", [
            "field": "initials", "pageID": try T068Wire.object(T068Wire.page),
            "bounds": try T068Wire.object(T068Wire.bounds), "mark": try T068Wire.object(mark.mark),
            "markID": T068Wire.uuid(15).uuidString
        ]))
    }

    @Test func visualMarksCannotEnterSignatureFieldValueStage() throws {
        let bytes = T068Fixture.make(.plain)
        let manifest = PageManifest(pageIDs: [T068Wire.page, PageID(rawValue: T068Wire.uuid(16))])
        let stage = WorkerStageDescriptor(stageID: T068Wire.uuid(5), resourceIdentifier: Data(repeating: 2, count: 16),
            byteLimit: 1_048_576)

        func formSetValueStage(_ command: FormCommand) throws -> FoundationStageRequest {
            let request = try T068Wire.control(.forms(command: command))
            let transport = WorkerTransportRequest(schemaVersion: 1, operation: request,
                sources: [T068Wire.source(request, bytes)], stage: stage)
            return FoundationStageRequest(transport: transport, manifest: manifest, phase: .formSetValue)
        }

        let control = try formSetValueStage(.setValue(FormValueChange(field: "person.name", value: .text("After"))))
        let admitted = try WorkerTransportCodec.decode(FoundationStageRequest.self, JSONEncoder().encode(control))
        #expect(admitted == control)
        for kind in ["typed", "drawn"] {
            let signature = try VisualSignature(signatureID: T068Wire.uuid(15), pageID: T068Wire.page,
                bounds: T068Wire.bounds, mark: T068Wire.mark(kind))
            let placement = try FormVisualPlacement(field: "initials", signature: signature)
            let payload = try JSONEncoder().encode(formSetValueStage(.placeVisualSignature(placement)))
            try T068Wire.expectError(.unsupportedContent) {
                _ = try WorkerTransportCodec.decode(FoundationStageRequest.self, payload)
            }
        }
    }

    @Test func certificateSigningPreparationIsAdmittedForExistingSignatureField() throws {
        let payload = try T068Wire.bytes(T068Wire.forms("prepareCertificateSigning", ["field": "initials"]))
        let admitted = try JSONDecoder().decode(OperationRequest.self, from: payload)
        try admitted.validate()
        try #require(T068Wire.canonical(T068Wire.object(admitted)) == payload,
            "The selected field and the operation's session and revision bindings must survive admission")
    }

    @Test func certificateSigningPreparationRejectsMalformedOrAmbiguousPayloads() throws {
        let malformed: [(String, Any)] = [
            ("missing field", [:] as [String: String]),
            ("null field", ["field": NSNull()]),
            ("non-string field", ["field": 7]),
            ("empty field", ["field": ""]),
            ("invalid field key", ["field": "person..initials"]),
            ("non-object payload", "initials"),
            ("extra payload key", ["field": "initials", "unexpected": "value"])
        ]
        for (reason, payload) in malformed {
            try T068Wire.refuse(["forms": ["command": ["prepareCertificateSigning": payload]]], reason)
        }
        try T068Wire.refuse(T068Wire.forms("prepareCertificateSignature", ["field": "initials"]), "unknown tag")
        let tags: [String: Any] = ["prepareCertificateSigning": ["field": "initials"], "inventory": [:] as [String: String]]
        try T068Wire.refuse(["forms": ["command": tags]], "multiple tags")
    }

    @Test func certificateSigningPreparationRefusesRuntimeAdmission() async throws {
        let preparation = try CertificateSigningPreparation(field: "initials")
        let request = try T068Wire.control(.forms(command: .prepareCertificateSigning(preparation)))
        let source = T068Wire.source(request, Data("T073 descriptor-only control".utf8))
        let stage = WorkerStageDescriptor(stageID: T068Wire.uuid(5), resourceIdentifier: Data(repeating: 2, count: 16), byteLimit: 4096)
        let transport = WorkerTransportRequest(schemaVersion: 1, operation: request, sources: [source], stage: stage)
        let legacy = try JSONEncoder().encode(transport)
        try T068Wire.expectError(.unsupportedContent) { _ = try WorkerTransportCodec.decodeRequest(legacy) }

        let manifest = PageManifest(pageIDs: [T068Wire.page])
        for phase in [FoundationStagePhase.formInventory, .formSetValue, .selectiveFlatten, .readerInspect] {
            let foundation = FoundationStageRequest(transport: transport, manifest: manifest, phase: phase)
            let modern = try JSONEncoder().encode(foundation)
            try T068Wire.expectError(.unsupportedContent) { try foundation.validate() }
            try T068Wire.expectError(.unsupportedContent) { _ = try WorkerTransportCodec.decode(FoundationStageRequest.self, modern) }
        }

        let inspection = PermissionInspection(source: source, permissions: T068Wire.permissions(fill: true), certificateSignatures: .absent)
        try T068Wire.expectError(.unsupportedContent) {
            try PermissionAuthorizer.authorize(.sign, request: request, source: source, inspection: inspection)
        }

        let scheduler = try OperationScheduler<Bool> { _, _ in
            Issue.record("Certificate signing preparation reached the executor")
            return SchedulerCompletion(result: .success(true), drain: .drained)
        }
        do {
            try await scheduler.submit(request)
            Issue.record("Certificate signing preparation was queued")
        } catch { #expect(error.code == .unsupportedContent) }
        let snapshot = await scheduler.snapshot(for: request.operationID)
        #expect(snapshot?.request == nil)
    }

    @Test func signingPreparationDecodesOnlyOnItsReadOnlyPhase() throws {
        let inventory = try signingPreparationInventoryControl()
        let operation = try T068Wire.control(.forms(command: .prepareCertificateSigning(
            CertificateSigningPreparation(field: "initials"))))
        let stage = WorkerStageDescriptor.readOnlyCorrelation(inventory.transport.stage.stageID)
        let transport = WorkerTransportRequest(schemaVersion: 1, operation: operation,
            sources: inventory.transport.sources, stage: stage)
        let request = FoundationStageRequest(transport: transport, manifest: inventory.manifest, phase: .formSigningPreparation)
        let wire = try JSONEncoder().encode(request)
        let decoded = try WorkerTransportCodec.decode(FoundationStageRequest.self, wire)
        #expect(decoded.phase == .formSigningPreparation)
        #expect(!decoded.phase.requiresStage)
        #expect(decoded.transport.operation == operation)
        #expect(decoded.transport.sources == inventory.transport.sources)
        #expect(decoded.replyCorrelation == inventory.transport.sources.first?.revision)
        try T068Wire.expectError(.unsupportedContent) { try decoded.validateForExecution() }
        try decoded.validateForWorkerExecution(hasCredential: false)
        try T068Wire.expectError(.unsupportedContent) { try decoded.validateForWorkerExecution(hasCredential: true) }
        let wrongPhase = FoundationStageRequest(transport: transport, manifest: inventory.manifest, phase: .formInventory)
        try T068Wire.expectError(.unsupportedContent) { try wrongPhase.validateForWorkerExecution(hasCredential: false) }
        try T068Wire.expectError(.unsupportedContent) {
            try FoundationStageRequest(transport: inventory.transport, manifest: inventory.manifest,
                phase: .formSigningPreparation).validateForWorkerExecution(hasCredential: false)
        }

        let rawRequest = try #require(T068Wire.object(request) as? [String: Any])
        let rawTransport = try #require(rawRequest["transport"] as? [String: Any])
        let sources = try #require(rawTransport["sources"] as? [[String: Any]])
        var wrongSource = try #require(sources.first)
        var wrongRevision = try #require(wrongSource["revision"] as? [String: Any])
        wrongRevision["revisionID"] = try T068Wire.object(RevisionID(rawValue: T068Wire.uuid(22)))
        wrongSource["revision"] = wrongRevision
        let mutations: [(String, Any)] = [
            ("operation", try T068Wire.object(inventory.transport.operation)),
            ("stage", try T068Wire.object(inventory.transport.stage)),
            ("sources", [] as [[String: Any]]),
            ("sources", sources + sources),
            ("sources", [wrongSource])
        ]
        for (key, replacement) in mutations {
            var mutatedTransport = rawTransport
            mutatedTransport[key] = replacement
            var mutatedRequest = rawRequest
            mutatedRequest["transport"] = mutatedTransport
            #expect(throws: (any Error).self) {
                try WorkerTransportCodec.decode(FoundationStageRequest.self, T068Wire.canonical(mutatedRequest))
            }
        }
        var requestWithDestination = rawRequest
        requestWithDestination["imageExtractionDestinationID"] = T068Wire.uuid(23).uuidString
        try T068Wire.expectError(.unsupportedContent) {
            _ = try WorkerTransportCodec.decode(FoundationStageRequest.self, T068Wire.canonical(requestWithDestination))
        }
        try T068Wire.expectError(.unsupportedContent) {
            _ = try WorkerTransportCodec.decodeRequest(T068Wire.canonical(rawTransport))
        }
    }

    @Test func signingPreparationReplyOnlyAdmitsBoundEligibility() throws {
        let inventory = try signingPreparationInventoryControl()
        let operation = try T068Wire.control(.forms(command: .prepareCertificateSigning(
            CertificateSigningPreparation(field: "initials"))))
        let stage = WorkerStageDescriptor.readOnlyCorrelation(inventory.transport.stage.stageID)
        let request = FoundationStageRequest(transport: .init(schemaVersion: 1, operation: operation,
            sources: inventory.transport.sources, stage: stage), manifest: inventory.manifest, phase: .formSigningPreparation)
        let cleanup = FoundationStageCleanup(operationID: operation.operationID, stageID: stage.stageID, received: 1, closed: 1)
        let envelope = FoundationStageReply(schemaVersion: 2, operationID: operation.operationID, sessionID: operation.sessionID,
            revision: request.replyCorrelation, stageID: stage.stageID, inspection: nil, stage: nil, error: nil, cleanup: cleanup)
        var rawReply = try #require(T068Wire.object(envelope) as? [String: Any])
        let eligibility: [String: Any] = ["field": "initials", "eligible": true]
        rawReply["signingEligibility"] = eligibility

        func decode(_ payload: [String: Any]) throws -> FoundationStageReply {
            try FoundationStageReply.decode(T068Wire.canonical(payload), for: request)
        }

        let reply = try decode(rawReply)
        #expect(reply.signingEligibility == FoundationSigningEligibility(field: "initials", eligible: true))
        #expect(reply.revision == request.replyCorrelation)
        #expect(reply.cleanup == cleanup)
        #expect(try T068Wire.canonical(T068Wire.object(reply)) == T068Wire.canonical(rawReply))
        var inventoryFailure = rawReply
        inventoryFailure["error"] = ["code": OperationErrorCode.verificationFailed.rawValue]
        #expect(throws: (any Error).self) {
            try FoundationStageReply.decode(T068Wire.canonical(inventoryFailure), for: inventory)
        }
        inventoryFailure.removeValue(forKey: "signingEligibility")
        let inventoryControl = try FoundationStageReply.decode(T068Wire.canonical(inventoryFailure), for: inventory)
        #expect(inventoryControl.error?.code == .verificationFailed)

        var badRevision = try #require(rawReply["revision"] as? [String: Any])
        badRevision["contentHash"] = String(repeating: "0", count: 64)
        let mutations: [(String, Any?)] = [
            ("signingEligibility", nil), ("signingEligibility", NSNull()),
            ("signingEligibility", ["field": "other", "eligible": true]),
            ("signingEligibility", ["field": "initials"]),
            ("signingEligibility", ["field": "initials", "eligible": NSNull()]),
            ("signingEligibility", ["field": "initials", "eligible": true, "identity": "unexpected"]),
            ("operationID", T068Wire.uuid(23).uuidString),
            ("sessionID", try T068Wire.object(SessionID(rawValue: T068Wire.uuid(23)))),
            ("stageID", T068Wire.uuid(23).uuidString), ("revision", badRevision),
            ("cleanup", try T068Wire.object(FoundationStageCleanup(operationID: cleanup.operationID,
                stageID: cleanup.stageID, received: 2, closed: 2))),
            ("cleanup", try T068Wire.object(FoundationStageCleanup(operationID: cleanup.operationID,
                stageID: cleanup.stageID, received: 1, closed: 0))),
            ("stage", try T068Wire.object(WorkerStageReceipt(contentHash: request.replyCorrelation.contentHash, byteCount: 1))),
            ("publication", "unexpected")
        ]
        for (key, replacement) in mutations {
            var mutated = rawReply
            mutated[key] = replacement
            #expect(throws: (any Error).self) { try decode(mutated) }
        }
        for code in [OperationErrorCode.cancelled, .verificationFailed] {
            var failed = rawReply
            failed["error"] = ["code": code.rawValue]
            #expect(throws: (any Error).self) { try decode(failed) }
            failed.removeValue(forKey: "signingEligibility")
            let failure = try decode(failed)
            #expect(failure.error?.code == code)
            #expect(failure.signingEligibility == nil)
        }
    }

    private func signingPreparationInventoryControl() throws -> FoundationStageRequest {
        let operation = try T068Wire.control(.forms(command: .inventory))
        let source = T068Wire.source(operation, Data("T073 wire control".utf8))
        let stage = WorkerStageDescriptor(stageID: T068Wire.uuid(5), resourceIdentifier: Data(repeating: 2, count: 16), byteLimit: 4096)
        let control = FoundationStageRequest(transport: .init(schemaVersion: 1, operation: operation, sources: [source], stage: stage),
            manifest: PageManifest(pageIDs: [T068Wire.page]), phase: .formInventory)
        return try WorkerTransportCodec.decode(FoundationStageRequest.self, JSONEncoder().encode(control))
    }

    @Test func existingCertificateSignaturePolicyReusesSourceRequestAndActionBoundConsent() throws {
        let bytes = T068Fixture.make(.signed)
        let raw = try T068PDF(bytes)
        let field = try #require(try raw.fields()["certification"])
        let signature = try #require(T068PDF.dictionary(field, "V"))
        #expect(T068PDF.name(signature, "Type") == "Sig")
        let range = try T068PDF.numbers(signature, "ByteRange")
        try #require(range.count == 4)
        #expect(range[0] == 0 && range[1] > 0 && range[1] < range[2])
        #expect(range[2] + range[3] == CGFloat(bytes.count))
        let request = try T068Wire.control(.review(command: .placeVisualSignature(
            pageID: T068Wire.page, annotationID: T068Wire.uuid(15), bounds: T068Wire.bounds, mark: T068Wire.mark("typed"))))
        let source = T068Wire.source(request, bytes)
        let inspection = PermissionInspection(source: source, permissions: T068Wire.permissions(fill: true), certificateSignatures: .present)
        let possibleWarning = try PermissionAuthorizer.warning(for: .sign, request: request, source: source, inspection: inspection)
        let warning = try #require(possibleWarning)
        #expect(SignatureInvalidationWarning.message == "This operation may invalidate existing certificate-based signatures. Signature validity has not been verified.")
        try T068Wire.expectError(.fidelityRequiresReview) {
            try PermissionAuthorizer.authorize(.sign, request: request, source: source, inspection: inspection)
        }
        let consent = SignatureInvalidationConsent(acknowledging: warning)
        try PermissionAuthorizer.authorize(.sign, request: request, source: source, inspection: inspection, consent: consent)
        try T068Wire.expectError(.fidelityRequiresReview) {
            try PermissionAuthorizer.authorize(.fill, request: request, source: source, inspection: inspection, consent: consent)
        }
        let other = try T068Wire.control(.review(command: .placeVisualSignature(
            pageID: T068Wire.page, annotationID: T068Wire.uuid(16), bounds: T068Wire.bounds, mark: T068Wire.mark("typed"))))
        try T068Wire.expectError(.fidelityRequiresReview) {
            try PermissionAuthorizer.authorize(.sign, request: other, source: source, inspection: inspection, consent: consent)
        }
        let changed = T068Wire.source(request, bytes + Data([0x0A]))
        let refreshed = PermissionInspection(source: changed, permissions: T068Wire.permissions(fill: true), certificateSignatures: .present)
        try T068Wire.expectError(.fidelityRequiresReview) {
            try PermissionAuthorizer.authorize(.sign, request: request, source: changed, inspection: refreshed, consent: consent)
        }
    }

    @Test func selectedFlattenRequiresExactStoredAppearanceAndBoundLossConsent() throws {
        let approved = try T068Wire.flatten()
        try T068Wire.admit(approved)
        let payload = try #require(approved["flatten"] as? [String: Any])
        let consent = try #require(payload["consent"] as? [String: Any])
        var noConsent = payload
        noConsent.removeValue(forKey: "consent")
        try T068Wire.refuse(["flatten": noConsent], "loss acknowledgement missing")
        let selection = try #require(payload["selection"] as? [[String: Any]])
        let variants: [(key: String, value: Any, reason: String)] = [
            ("selection", Array(selection.dropLast()), "consent covers only a different selection"),
            ("revisionID", try T068Wire.object(RevisionID(rawValue: T068Wire.uuid(19))), "consent is for a different base revision"),
            ("acknowledgedLoss", "appearance", "consent does not acknowledge loss of editability")
        ]
        for variant in variants {
            var changedConsent = consent
            changedConsent[variant.key] = variant.value
            var changedPayload = payload
            changedPayload["consent"] = changedConsent
            try T068Wire.refuse(["flatten": changedPayload], variant.reason)
        }
        var regenerated = payload
        regenerated["appearance"] = "regenerate"
        try T068Wire.refuse(["flatten": regenerated], "flatten may only reuse exact stored appearances")
    }

    @Test(arguments: [T068Fixture.Kind.missing, .stale, .malformed, .unregistered, .needsAppearances])
    func unsafeStoredAppearanceFixturesPassSchemaAdmission(kind: T068Fixture.Kind) throws {
        try checkUnsafeStoredAppearanceFixture(kind)
        try T068Wire.admit(T068Wire.flatten())
    }

    @Test(arguments: [T068Fixture.Kind.missing, .stale, .malformed, .unregistered, .needsAppearances])
    func unsafeStoredAppearanceFixturesKeepValidPairedSelection(kind: T068Fixture.Kind) throws {
        try checkUnsafeStoredAppearanceFixture(kind)
    }

    private func checkUnsafeStoredAppearanceFixture(_ kind: T068Fixture.Kind) throws {
        let raw = try T068PDF(T068Fixture.make(kind))
        let plain = try T068PDF(T068Fixture.make(.plain))
        #expect(raw.document.numberOfPages == 2)
        let annotations = try raw.annotations(1), baseline = try plain.annotations(1)
        let widget = try #require(annotations.first { T068PDF.text($0, "NM") == "T068-person" })
        let square = try #require(annotations.first { T068PDF.text($0, "NM") == T068Fixture.squareID })
        let baselineWidget = try #require(baseline.first { T068PDF.text($0, "NM") == "T068-person" })
        let baselineSquare = try #require(baseline.first { T068PDF.text($0, "NM") == T068Fixture.squareID })
        let parent = try #require(T068PDF.dictionary(widget, "Parent"))
        let kids = try #require(T068PDF.array(parent, "Kids"))
        let page = try #require(raw.document.page(at: 1)?.dictionary)
        #expect(T068PDF.name(widget, "Subtype") == "Widget")
        #expect(T068PDF.name(square, "Subtype") == "Square")
        #expect(T068PDF.text(widget, "V") == "Before")
        #expect(T068PDF.text(parent, "T") == "person")
        #expect(try T068PDF.dictionaries(kids) == [widget])
        #expect(T068PDF.dictionary(widget, "P") == page)
        #expect(try T068PDF.rectangle(widget) == T068PDF.rectangle(baselineWidget))
        #expect(try T068PDF.rectangle(square) == T068PDF.rectangle(baselineSquare))
        let validSquareAppearance = try #require(try T068PDF.appearance(baselineSquare))
        #expect(try T068PDF.appearance(square) == validSquareAppearance)
        let fields = try raw.fields()
        var expectedFields = Set(try plain.fields().keys)
        if kind == .unregistered { expectedFields.remove("person.name") }
        else { #expect(fields["person.name"] == widget) }
        #expect(Set(fields.keys) == expectedFields)
        switch kind {
        case .missing:
            #expect(T068PDF.object(widget, "AP") == nil)
        case .stale:
            let payload = try #require(try T068PDF.appearance(widget))
            #expect(String(decoding: payload, as: UTF8.self).contains("(Outdated)"))
        case .malformed:
            let appearance = try #require(T068PDF.dictionary(widget, "AP"))
            let states = try #require(T068PDF.dictionary(appearance, "N"))
            #expect(T068PDF.stream(states, "WrongShape") != nil)
            #expect(T068PDF.name(widget, "AS") == nil)
            #expect(try T068PDF.appearance(widget) == nil)
        case .unregistered, .needsAppearances:
            let validWidgetAppearance = try #require(try T068PDF.appearance(baselineWidget))
            #expect(try T068PDF.appearance(widget) == validWidgetAppearance)
            var needsAppearances = false
            let catalog = try #require(raw.document.catalog)
            let form = try #require(T068PDF.dictionary(catalog, "AcroForm"))
            #expect(CGPDFDictionaryGetBoolean(form, "NeedAppearances", &needsAppearances))
            #expect(needsAppearances == (kind == .needsAppearances))
        default:
            Issue.record("Unexpected appearance fixture: \(kind.rawValue)")
        }
    }

    @Test func deferredStructuralAuthoringIsNotAnAdmittedCommand() throws {
        try T068Wire.refuse(T068Wire.forms("createField", [:]), "new field authoring is deferred")
        try T068Wire.refuse(T068Wire.forms("createRadioGroup", [:]), "radio group authoring is deferred")
        try T068Wire.refuse(T068Wire.forms("createSignatureField", [:]), "signature field authoring is deferred")
    }
}

final class T068FixtureEvidenceTests: XCTestCase {
    func testArchiveExactInputsForIndependentReadback() throws {
        for kind in T068Fixture.Kind.allCases {
            let bytes = T068Fixture.make(kind)
            let attachment = XCTAttachment(data: bytes, uniformTypeIdentifier: "com.adobe.pdf")
            attachment.name = "T068-\(kind.rawValue).pdf"
            attachment.lifetime = .keepAlways
            add(attachment)
            XCTAssertEqual(try T068PDF(bytes).document.numberOfPages, 2, kind.rawValue)
        }
    }
}

@Suite("T069 typed Forms values and admission")
nonisolated struct FormValueTests {
    @Test func inventoryRoundTripsAndEnforcesNamesOptionsAndGroups() throws {
        let options = try [FormFieldOption(id: "Email", label: "Email"), FormFieldOption(id: "Phone", label: "Phone")]
        let field = try radioField(20, name: "person.contact", groupID: T068Wire.uuid(30), options: options)
        let other = try radioField(24, name: "office.contact", groupID: T068Wire.uuid(31), options: options)
        let inventory = try FormInventory(fields: [field, other])
        let decoded = try JSONDecoder().decode(FormInventory.self, from: JSONEncoder().encode(inventory))
        #expect(decoded == inventory)
        #expect(decoded.fields.first?.flags == FormFieldFlags(required: true, readOnly: true))

        let duplicateName = try radioField(24, name: field.fullyQualifiedName, groupID: T068Wire.uuid(31), options: options)
        let duplicateGroup = try radioField(24, name: other.fullyQualifiedName, groupID: T068Wire.uuid(30), options: options)
        for duplicate in [duplicateName, duplicateGroup] {
            try T068Wire.expectError(.unsupportedContent) { _ = try FormInventory(fields: [field, duplicate]) }
        }
        try T068Wire.expectError(.unsupportedContent) {
            _ = try radioField(20, name: "person.contact", groupID: T068Wire.uuid(30), options: [options[0], options[0]])
        }
        try T068Wire.expectError(.unsupportedContent) {
            _ = try radioField(20, name: "person.contact", groupID: nil, options: options)
        }
        var encoded = try #require(T068Wire.object(field) as? [String: Any])
        encoded["currentValue"] = ["radio": "Unlisted"]
        let badValue = try T068Wire.canonical(encoded)
        try T068Wire.expectError(.unsupportedContent) { _ = try JSONDecoder().decode(FormField.self, from: badValue) }
    }

    @Test func visualReusePolicyIsSeparateFromCertificateEvidenceAndCommand() throws {
        let reusable = try VisualSignature(signatureID: T068Wire.uuid(15), pageID: T068Wire.page, bounds: T068Wire.bounds,
            mark: T068Wire.mark("typed"), reusePolicy: .encryptedOptIn(assetID: T068Wire.uuid(16)))
        let decoded = try JSONDecoder().decode(VisualSignature.self, from: JSONEncoder().encode(reusable))
        #expect(decoded == reusable)
        let evidence = CertificateSignatureEvidence(revisionID: T068Wire.revision, status: .present)
        #expect(evidence.status == .present)
        let placement = try VisualSignature(signatureID: reusable.signatureID, pageID: reusable.pageID,
            bounds: reusable.bounds, mark: reusable.mark)
        let command = try FormVisualPlacement(field: "initials", signature: placement)
        _ = try T068Wire.control(.forms(command: .placeVisualSignature(command)))
        try T068Wire.expectError(.unsupportedContent) { _ = try FormVisualPlacement(field: "initials", signature: reusable) }
        let payload = try #require(T068Wire.object(command) as? [String: Any])
        for key in ["certificateStatus", "reusePolicy"] {
            var unexpected = payload
            unexpected[key] = "present"
            try T068Wire.refuse(T068Wire.forms("placeVisualSignature", unexpected), key)
        }
        var invalidBounds = payload
        var bounds = try #require(payload["bounds"] as? [String: Any])
        bounds["extra"] = true
        invalidBounds["bounds"] = bounds
        try T068Wire.refuse(T068Wire.forms("placeVisualSignature", invalidBounds), "unknown nested bounds field")
    }

    @Test func closedDecoderRefusesUnknownNullAndOversizedValues() throws {
        try T068Wire.admit(T068Wire.set("accepted", "checkbox", false))
        try T068Wire.admit(T068Wire.set("person.name", "text", "Élodie"))
        try T068Wire.refuse(T068Wire.set("person.name", "text", NSNull()), "null value")
        try T068Wire.refuse(T068Wire.set("topics", "list", ["design", "design"]), "duplicate option values")
        try T068Wire.refuse(T068Wire.forms("setValue", ["field": "person.name", "appearance": "regenerate",
            "value": ["text": "After", "combo": "north"]]), "competing value tags")
        try T068Wire.refuse(T068Wire.forms("inventory", ["extra": true]), "nonempty inventory payload")
        let oversized = try T068Wire.bytes(T068Wire.set("topics", "list", (0...128).map { "option-\($0)" }))
        try T068Wire.expectError(.resourceLimit) { _ = try JSONDecoder().decode(OperationRequest.self, from: oversized) }
    }

    @Test func flattenRequiresAnExactOrderedSelection() throws {
        let wire = try T068Wire.flatten()
        try T068Wire.admit(wire)
        var payload = try #require(wire["flatten"] as? [String: Any])
        let selection = try #require(payload["selection"] as? [[String: Any]])
        let originalConsent = try #require(payload["consent"] as? [String: Any])
        var consent = originalConsent
        consent["selection"] = Array(selection.reversed())
        payload["consent"] = consent
        try T068Wire.refuse(["flatten": payload], "reordered consent")
        consent["selection"] = [selection[0], selection[0]]
        payload["selection"] = consent["selection"]
        payload["consent"] = consent
        try T068Wire.refuse(["flatten": payload], "duplicate targets even with matching consent")
        var mixed = selection
        mixed[0]["annotationID"] = T068Wire.uuid(14).uuidString
        payload["selection"] = mixed
        payload["consent"] = originalConsent
        try T068Wire.refuse(["flatten": payload], "widget with conflicting annotation identity")
    }

    @Test func widgetIdentityBindsFlattenConsentEvenForSamePageAndField() throws {
        let page = try T068Wire.object(T068Wire.page)
        let first: [String: Any] = ["kind": "widget", "pageID": page, "field": "contact", "widgetID": T068Wire.uuid(21).uuidString]
        var second = first
        second["widgetID"] = T068Wire.uuid(22).uuidString
        func command(_ selected: [[String: Any]], _ acknowledged: [[String: Any]]) throws -> [String: Any] {
            ["flatten": ["selection": selected, "appearance": "exactStored", "consent": [
                "selection": acknowledged, "revisionID": try T068Wire.object(T068Wire.revision), "acknowledgedLoss": "editability"
            ]]]
        }
        try T068Wire.admit(command([first, second], [first, second]))
        try T068Wire.refuse(command([first], [second]), "different widget")
        var unidentified = first
        unidentified.removeValue(forKey: "widgetID")
        try T068Wire.refuse(command([unidentified], [unidentified]), "missing widget identity")
    }

    @Test func choiceModeIsExplicitAndConstrainsBothValues() throws {
        let widget = try FormWidget(widgetID: T068Wire.uuid(21), pageID: T068Wire.page, bounds: T068Wire.bounds)
        let option = try FormFieldOption(id: "north", label: "North")
        let field = try FormField(fieldID: T068Wire.uuid(20), fullyQualifiedName: "region", type: .choice,
            widgets: [widget], choiceMode: .singleSelectList, options: [option])
        var fields = try #require(T068Wire.object(field) as? [String: Any])
        fields["choiceMode"] = "singleSelectList"
        let bytes = try T068Wire.canonical(fields)
        let decoded = try JSONDecoder().decode(FormField.self, from: bytes)
        #expect(try T068Wire.canonical(T068Wire.object(decoded)) == bytes)
        fields["defaultValue"] = ["combo": "north"]
        fields["currentValue"] = ["list": ["north"]]
        #expect(throws: (any Error).self) { try JSONDecoder().decode(FormField.self, from: T068Wire.canonical(fields)) }
    }

    @Test func admittedCommandsRefuseDispatchBeforeWorkIsQueued() async throws {
        let bytes = Data("T069 descriptor-only control".utf8)
        let stage = WorkerStageDescriptor(stageID: T068Wire.uuid(5), resourceIdentifier: Data(repeating: 2, count: 16), byteLimit: 4096)
        let control = try T068Wire.control()
        let controlTransport = WorkerTransportRequest(schemaVersion: 1, operation: control,
            sources: [T068Wire.source(control, bytes)], stage: stage)
        let decodedTransport = try WorkerTransportCodec.decodeRequest(JSONEncoder().encode(controlTransport))
        #expect(decodedTransport == controlTransport)
        let manifest = PageManifest(pageIDs: [T068Wire.page])
        let inspectionRequest = try T068Wire.control(.foundationRoundTrip(regenerating: .init(pageIDs: [T068Wire.page])))
        let inspectionTransport = WorkerTransportRequest(schemaVersion: 1, operation: inspectionRequest,
            sources: [T068Wire.source(inspectionRequest, bytes)], stage: stage)
        let inspectionControl = FoundationStageRequest(transport: inspectionTransport, manifest: manifest, phase: .inspect)
        let decodedInspection = try WorkerTransportCodec.decode(FoundationStageRequest.self, JSONEncoder().encode(inspectionControl))
        #expect(decodedInspection == inspectionControl)
        let flatten = try JSONDecoder().decode(OperationRequest.self, from: T068Wire.bytes(T068Wire.flatten()))
        let signature = try VisualSignature(signatureID: T068Wire.uuid(15), pageID: T068Wire.page,
            bounds: T068Wire.bounds, mark: T068Wire.mark("typed"))
        let placement = try T068Wire.control(.forms(command: .placeVisualSignature(FormVisualPlacement(field: "initials", signature: signature))))
        let scheduler = try OperationScheduler<Bool> { _, _ in
            Issue.record("An unimplemented T069 command reached the executor")
            return SchedulerCompletion(result: .success(true), drain: .drained)
        }
        for request in [placement, flatten] {
            let source = T068Wire.source(request, bytes)
            let transport = WorkerTransportRequest(schemaVersion: 1, operation: request, sources: [source], stage: stage)
            let legacy = try JSONEncoder().encode(transport)
            try T068Wire.expectError(.unsupportedContent) { _ = try WorkerTransportCodec.decodeRequest(legacy) }
            let foundation = FoundationStageRequest(transport: transport, manifest: manifest, phase: .inspect)
            let modern = try JSONEncoder().encode(foundation)
            try T068Wire.expectError(.unsupportedContent) { _ = try WorkerTransportCodec.decode(FoundationStageRequest.self, modern) }
            let inspection = PermissionInspection(source: source, permissions: T068Wire.permissions(fill: true, role: .owner),
                certificateSignatures: .absent)
            try T068Wire.expectError(request == flatten ? .permissionDenied : .unsupportedContent) {
                try PermissionAuthorizer.authorize(.fill, request: request, source: source, inspection: inspection)
            }
            do {
                try await scheduler.submit(request)
                Issue.record("An unimplemented T069 command was queued")
            } catch { #expect(error.code == .unsupportedContent) }
            let snapshot = await scheduler.snapshot(for: request.operationID)
            #expect(snapshot?.request.operationID == nil)
        }
    }

    private func radioField(_ id: Int, name: String, groupID: UUID?, options: [FormFieldOption]) throws -> FormField {
        let widgets = try [
            FormWidget(widgetID: T068Wire.uuid(id + 1), pageID: T068Wire.page, bounds: T068Wire.bounds, radioOptionID: "Email"),
            FormWidget(widgetID: T068Wire.uuid(id + 2), pageID: T068Wire.page, bounds: T068Wire.bounds, radioOptionID: "Phone")
        ]
        return try FormField(fieldID: T068Wire.uuid(id), fullyQualifiedName: name, type: .radio, widgets: widgets,
            flags: .init(required: true, readOnly: true), options: options, groupID: groupID,
            defaultValue: .radio("Email"), currentValue: .radio("Phone"), appearanceState: .stored)
    }
}

private nonisolated enum T068Wire {
    static func uuid(_ value: Int) -> UUID { UUID(uuidString: String(format: "68000000-0000-0000-0000-%012d", value))! }
    static let page = PageID(rawValue: uuid(11)), revision = RevisionID(rawValue: uuid(2))
    static let bounds = PDFRect(x: 30, y: 70, width: 120, height: 24)

    static func control(_ command: DocumentCommand = .extractPages(range: .init(pageIDs: [T068Wire.page]))) throws -> OperationRequest {
        let request = OperationRequest(operationID: uuid(3), sessionID: SessionID(rawValue: uuid(1)),
                                       expectedRevisionID: revision, command: command, idempotencyKey: uuid(4))
        try request.validate()
        let decoded = try JSONDecoder().decode(OperationRequest.self, from: JSONEncoder().encode(request))
        try #require(decoded == request)
        return decoded
    }

    static func object<T: Encodable>(_ value: T) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value), options: .fragmentsAllowed)
    }
    static func canonical(_ value: Any) throws -> Data { try JSONSerialization.data(withJSONObject: value, options: .sortedKeys) }

    static func bytes(_ command: [String: Any]) throws -> Data {
        var root = try #require(object(control()) as? [String: Any])
        let prior = root.removeValue(forKey: "command")
        try #require(prior != nil)
        let unchanged = try canonical(root)
        root["command"] = command
        let encoded = try canonical(root)
        var check = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        check.removeValue(forKey: "command")
        try #require(canonical(check) == unchanged)
        return encoded
    }

    static func admit(_ command: [String: Any]) throws {
        let input = try bytes(command)
        let decoded: OperationRequest
        do { decoded = try JSONDecoder().decode(OperationRequest.self, from: input) }
        catch {
            Issue.record("T068 schema-admission RED (no Forms/Flatten runtime reached): \(error)")
            throw error
        }
        try decoded.validate()
        try #require(canonical(object(decoded)) == input, "All proposed command and existing envelope fields must survive")
    }

    static func refuse(_ command: [String: Any], _ reason: String) throws {
        let input = try bytes(command)
        do {
            let decoded = try JSONDecoder().decode(OperationRequest.self, from: input)
            try decoded.validate()
            Issue.record("Unexpected schema admission: \(reason)")
        } catch is DecodingError {} catch is OperationError {}
    }

    static func forms(_ key: String, _ payload: [String: Any]) -> [String: Any] {
        ["forms": ["command": [key: payload]]]
    }

    static func set(_ field: String, _ kind: String, _ value: Any) -> [String: Any] {
        forms("setValue", ["field": field, "value": [kind: value], "appearance": "regenerate"])
    }

    static func flatten() throws -> [String: Any] {
        let pageID = try object(page)
        let selection: [[String: Any]] = [
            ["kind": "widget", "pageID": pageID, "field": "person.name", "widgetID": uuid(13).uuidString],
            ["kind": "annotation", "pageID": pageID, "annotationID": uuid(14).uuidString]
        ]
        return ["flatten": ["selection": selection, "appearance": "exactStored", "consent": [
            "selection": selection, "revisionID": try object(revision), "acknowledgedLoss": "editability"
        ]]]
    }

    static func mark(_ kind: String) -> ReviewVisualMark {
        if kind == "typed" { return .typed(text: "T068 Example", fontName: "Helvetica") }
        return .drawn(strokes: [[.init(x: 0, y: 0), .init(x: 18, y: 10), .init(x: 36, y: 2)]])
    }

    static func permissions(fill: Bool, role: AuthenticatedRole = .none) -> PermissionSnapshot {
        .init(encrypted: role != .none, locked: false, authenticatedRole: role, canCopy: true, canEdit: true,
              canAnnotate: true, canFill: fill, canSign: true, canPrint: true)
    }

    static func source(_ request: OperationRequest, _ bytes: Data) -> WorkerSourceDescriptor {
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return .init(operationID: request.operationID, sessionID: request.sessionID,
                     revision: .init(revisionID: request.expectedRevisionID, contentHash: hash),
                     identity: .init(resourceIdentifier: Data(repeating: 1, count: 16), contentHash: hash), byteCount: Int64(bytes.count))
    }

    static func expectError(_ code: OperationErrorCode, _ action: () throws -> Void) throws {
        do { try action(); Issue.record("Expected \(code)") }
        catch let error as OperationError { #expect(error.code == code) }
    }
}

nonisolated enum T068Fixture {
    enum Kind: String, CaseIterable, Sendable {
        case plain, xfa, script, action, signed, restricted, missing, stale, malformed, unregistered, needsAppearances, storedReference
    }

    static let widgets: [(id: String, page: Int, rect: CGRect)] = [
        ("T068-person", 1, CGRect(x: 30, y: 292, width: 140, height: 24)),
        ("T068-accepted", 1, CGRect(x: 30, y: 250, width: 18, height: 18)),
        ("T068-email", 1, CGRect(x: 30, y: 214, width: 18, height: 18)),
        ("T068-phone", 1, CGRect(x: 65, y: 214, width: 18, height: 18)),
        ("T068-topics", 1, CGRect(x: 30, y: 150, width: 110, height: 48)),
        ("T068-region", 1, CGRect(x: 30, y: 110, width: 110, height: 24)),
        ("T068-initials", 1, CGRect(x: 30, y: 70, width: 120, height: 24)),
        ("T068-office", 2, CGRect(x: 30, y: 292, width: 140, height: 24))
    ]
    static let squareID = "68000000-0000-0000-0000-000000000014"
    static let squareRect = CGRect(x: 215, y: 260, width: 32, height: 32)

    static func make(_ kind: Kind) -> Data {
        make(kind, personAppearancePayload: nil)
    }

    static func make(_ kind: Kind, personAppearancePayload: String?, personAppearanceExtraResources: String = "") -> Data {
        let signed = kind == .signed || kind == .restricted
        let reference = kind == .storedReference
        let range = "[0 9999999991 9999999992 9999999993]"
        let placeholder = "<3000" + String(repeating: "0", count: 124) + ">"
        let action = switch kind {
        case .action: " /OpenAction << /S /Named /N /NextPage >>"
        case .script: #" /OpenAction << /S /JavaScript /JS (app.alert\("T068_SCRIPT_SENTINEL"\);) >>"#
        default: ""
        }
        let perms = kind == .restricted ? " /Perms << /DocMDP 29 0 R >>" : ""
        let font = "/Font << /Helv 7 0 R >>"
        let fields = (kind == .unregistered || reference ? "" : "8 0 R ") + "10 0 R 12 0 R 13 0 R 16 0 R 17 0 R 18 0 R" + (signed ? " 28 0 R" : "")
        let selected = reference ? "" : "9 0 R 19 0 R "
        let signature = signed ? " 28 0 R" : ""
        let textAppearanceEntry = kind == .missing ? "" : kind == .malformed ? " /AP << /N << /WrongShape 20 0 R >> >>" : " /AP << /N 20 0 R >>"
        let xfa = kind == .xfa ? " /XFA 27 0 R" : ""
        let generate = kind == .needsAppearances ? "true" : "false"
        let mdp = kind == .restricted ? " /Reference [<< /Type /SigRef /TransformMethod /DocMDP /TransformParams << /Type /TransformParams /P 1 /V /1.2 >> >>]" : ""
        func stream(_ payload: String, _ attributes: String = "") -> String {
            "<< /Length \(payload.utf8.count) \(attributes) >>\nstream\n\(payload)\nendstream"
        }
        func appearance(_ width: Int, _ height: Int, _ payload: String, _ resources: String = "") -> String {
            stream(payload, "/Type /XObject /Subtype /Form /BBox [0 0 \(width) \(height)] /Matrix [1 0 0 1 0 0] /Resources << \(resources) >>")
        }
        func textAppearance(_ value: String, _ width: Int) -> String {
            appearance(width, 24, "0.91 0.96 0.99 rg 0 0 \(width) 24 re f\n0 g BT /Helv 12 Tf 4 7 Td (\(value)) Tj ET", font)
        }
        func widget(_ id: String, _ page: Int, _ rect: String, _ fields: String) -> String {
            "<< /Type /Annot /Subtype /Widget /NM (\(id)) /P \(page) 0 R /Rect [\(rect)] /F 4 \(fields) >>"
        }
        let personResources = personAppearanceExtraResources.isEmpty ? font : "\(font) \(personAppearanceExtraResources)"
        let personAppearance = personAppearancePayload.map { appearance(140, 24, $0, personResources) }
            ?? textAppearance(kind == .stale ? "Outdated" : "Before", 140)
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R /AcroForm 5 0 R\(action)\(perms) >>",
            "<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 320 360] /Resources << \(font) \(reference ? "/XObject << /StoredWidget 20 0 R /StoredSquare 26 0 R >>" : "") >> /Contents 6 0 R /Annots [\(selected)12 0 R 14 0 R 15 0 R 16 0 R 17 0 R 18 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 320 360] /Resources << \(font) >> /Contents 30 0 R /Annots [11 0 R\(signature)] >>",
            "<< /Fields [\(fields)] /DR << \(font) >> /DA (/Helv 12 Tf 0 g) /NeedAppearances \(generate)\(xfa) >>",
            stream("BT /Helv 12 Tf 26 334 Td (T068 PAGE ONE) Tj ET" + (reference ? "\nq 1 0 0 1 30 292 cm /StoredWidget Do Q\nq 1 0 0 1 215 260 cm /StoredSquare Do Q" : "")),
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
            "<< /T (person) /Kids [9 0 R] >>",
            widget("T068-person", 3, "30 292 170 316", "/Parent 8 0 R /FT /Tx /T (name) /Ff 2 /V (Before)\(textAppearanceEntry)"),
            "<< /T (office) /Kids [11 0 R] >>",
            widget("T068-office", 4, "30 292 170 316", "/Parent 10 0 R /FT /Tx /T (name) /Ff 1 /V (Read Only) /AP << /N 31 0 R >>"),
            widget("T068-accepted", 3, "30 250 48 268", "/FT /Btn /T (accepted) /V /Off /AS /Off /AP << /N << /Off 21 0 R /Approved 22 0 R >> >>"),
            "<< /FT /Btn /T (contact) /Ff 32768 /V /Email /Kids [14 0 R 15 0 R] >>",
            widget("T068-email", 3, "30 214 48 232", "/Parent 13 0 R /AS /Email /AP << /N << /Off 21 0 R /Email 22 0 R >> >>"),
            widget("T068-phone", 3, "65 214 83 232", "/Parent 13 0 R /AS /Off /AP << /N << /Off 21 0 R /Phone 22 0 R >> >>"),
            widget("T068-topics", 3, "30 150 140 198", "/FT /Ch /T (topics) /Ff 2097152 /Opt [[(design)(Design)] [(qa)(Quality)]] /V [(design)] /I [0] /AP << /N 23 0 R >>"),
            widget("T068-region", 3, "30 110 140 134", "/FT /Ch /T (region) /Ff 131072 /Opt [[(north)(North)] [(south)(South)]] /V (north) /AP << /N 24 0 R >>"),
            widget("T068-initials", 3, "30 70 150 94", "/FT /Sig /T (initials) /AP << /N 25 0 R >>"),
            "<< /Type /Annot /Subtype /Square /P 3 0 R /NM (\(squareID)) /Rect [215 260 247 292] /F 4 /AP << /N 26 0 R >> >>",
            personAppearance,
            appearance(18, 18, "1 g 0 0 18 18 re f 0 G 1 1 16 16 re S"),
            appearance(18, 18, "1 g 0 0 18 18 re f 0 G 1 1 16 16 re S 0.2 0.4 0.7 rg 4 4 10 10 re f"),
            appearance(110, 48, "0.8 0.9 1 rg 0 25 110 21 re f 0 g BT /Helv 12 Tf 4 32 Td (Design) Tj 0 -20 Td (Quality) Tj ET", font),
            textAppearance("North", 110), appearance(120, 24, "0.4 G 1 1 118 22 re S"),
            appearance(32, 32, "0.2 0.55 0.35 rg 2 2 28 28 re f"), stream("<xdp:xdp xmlns:xdp=\"http://ns.adobe.com/xdp/\"/>"),
            widget("T068-existing-cert", 4, "30 240 150 264", "/FT /Sig /T (certification) /V 29 0 R /AP << /N 25 0 R >>"),
            signed ? "<< /Type /Sig /Filter /Adobe.PPKLite /SubFilter /adbe.pkcs7.detached /ByteRange \(range) /Contents \(placeholder)\(mdp) >>" : "null",
            stream("BT /Helv 12 Tf 26 334 Td (T068 PAGE TWO) Tj ET"), textAppearance("Read Only", 140)
        ]
        var pdf = "%PDF-1.7\n"
        var offsets = [0]
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.utf8.count)
            pdf += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let xref = pdf.utf8.count
        pdf += "xref\n0 \(offsets.count)\n0000000000 65535 f \n"
        for offset in offsets.dropFirst() { pdf += String(format: "%010d 00000 n \n", offset) }
        pdf += "trailer\n<< /Size \(offsets.count) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        if signed, let contents = pdf.range(of: placeholder) {
            let start = pdf[..<contents.lowerBound].utf8.count, end = pdf[..<contents.upperBound].utf8.count
            let actual = String(format: "[0 %010d %010d %010d]", start, end, pdf.utf8.count - end)
            pdf = pdf.replacingOccurrences(of: range, with: actual)
        }
        return Data(pdf.utf8)
    }
}

private nonisolated struct T068PDF {
    enum Invalid: Error { case structure }
    let document: CGPDFDocument

    init(_ data: Data) throws {
        guard let provider = CGDataProvider(data: data as CFData), let pdf = CGPDFDocument(provider) else { throw Invalid.structure }
        document = pdf
    }

    func fields() throws -> [String: CGPDFDictionaryRef] {
        guard let catalog = document.catalog, let form = Self.dictionary(catalog, "AcroForm"),
              let roots = Self.array(form, "Fields") else { throw Invalid.structure }
        var result: [String: CGPDFDictionaryRef] = [:]
        func visit(_ node: CGPDFDictionaryRef, _ parents: [String], depth: Int) throws {
            guard depth < 16, let component = Self.text(node, "T"), !component.isEmpty else { throw Invalid.structure }
            let path = parents + [component]
            if Self.name(node, "FT") != nil {
                let name = path.joined(separator: ".")
                guard result.updateValue(node, forKey: name) == nil else { throw Invalid.structure }
            } else if let kids = Self.array(node, "Kids") {
                for child in try Self.dictionaries(kids) { try visit(child, path, depth: depth + 1) }
            } else { throw Invalid.structure }
        }
        for root in try Self.dictionaries(roots) { try visit(root, [], depth: 0) }
        return result
    }

    func annotations(_ page: Int) throws -> [CGPDFDictionaryRef] {
        guard let dictionary = document.page(at: page)?.dictionary else { throw Invalid.structure }
        guard let annots = Self.array(dictionary, "Annots") else { return [] }
        return try Self.dictionaries(annots)
    }

    static func dictionary(_ node: CGPDFDictionaryRef, _ key: String) -> CGPDFDictionaryRef? {
        var value: CGPDFDictionaryRef?; return CGPDFDictionaryGetDictionary(node, key, &value) ? value : nil
    }
    static func object(_ node: CGPDFDictionaryRef, _ key: String) -> CGPDFObjectRef? {
        var value: CGPDFObjectRef?; return CGPDFDictionaryGetObject(node, key, &value) ? value : nil
    }
    static func array(_ node: CGPDFDictionaryRef, _ key: String) -> CGPDFArrayRef? {
        var value: CGPDFArrayRef?; return CGPDFDictionaryGetArray(node, key, &value) ? value : nil
    }
    static func stream(_ node: CGPDFDictionaryRef, _ key: String) -> CGPDFStreamRef? {
        var value: CGPDFStreamRef?; return CGPDFDictionaryGetStream(node, key, &value) ? value : nil
    }
    static func name(_ node: CGPDFDictionaryRef, _ key: String) -> String? {
        var value: UnsafePointer<CChar>?; guard CGPDFDictionaryGetName(node, key, &value), let value else { return nil }
        return String(cString: value)
    }
    static func text(_ node: CGPDFDictionaryRef, _ key: String) -> String? {
        var value: CGPDFStringRef?; guard CGPDFDictionaryGetString(node, key, &value), let value else { return nil }
        return CGPDFStringCopyTextString(value) as String?
    }
    static func integer(_ node: CGPDFDictionaryRef, _ key: String) -> Int? {
        var value: CGPDFInteger = 0; return CGPDFDictionaryGetInteger(node, key, &value) ? value : nil
    }
    static func dictionaries(_ array: CGPDFArrayRef) throws -> [CGPDFDictionaryRef] {
        try (0..<CGPDFArrayGetCount(array)).map { index in
            var value: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(array, index, &value), let value else { throw Invalid.structure }; return value
        }
    }
    static func numbers(_ node: CGPDFDictionaryRef, _ key: String) throws -> [CGFloat] {
        guard let array = array(node, key) else { throw Invalid.structure }
        return try (0..<CGPDFArrayGetCount(array)).map { index in
            var value: CGPDFReal = 0
            guard CGPDFArrayGetNumber(array, index, &value), value.isFinite else { throw Invalid.structure }; return value
        }
    }
    static func strings(_ array: CGPDFArrayRef) throws -> [String] {
        try (0..<CGPDFArrayGetCount(array)).map { index in
            var value: CGPDFStringRef?
            guard CGPDFArrayGetString(array, index, &value), let value,
                  let string = CGPDFStringCopyTextString(value) else { throw Invalid.structure }
            return string as String
        }
    }
    static func options(_ node: CGPDFDictionaryRef) throws -> [[String]] {
        guard let options = array(node, "Opt") else { throw Invalid.structure }
        return try (0..<CGPDFArrayGetCount(options)).map { index in
            var pair: CGPDFArrayRef?
            guard CGPDFArrayGetArray(options, index, &pair), let pair else { throw Invalid.structure }
            return try strings(pair)
        }
    }
    static func rectangle(_ node: CGPDFDictionaryRef) throws -> CGRect {
        let coords = try numbers(node, "Rect")
        guard coords.count == 4 else { throw Invalid.structure }
        return CGRect(x: coords[0], y: coords[1], width: coords[2] - coords[0], height: coords[3] - coords[1])
    }
    static func normal(_ node: CGPDFDictionaryRef) -> CGPDFStreamRef? {
        guard let appearance = dictionary(node, "AP") else { return nil }
        if let states = dictionary(appearance, "N"), let selected = name(node, "AS") { return stream(states, selected) }
        return stream(appearance, "N")
    }
    static func decoded(_ stream: CGPDFStreamRef) throws -> Data {
        var format = CGPDFDataFormat.raw
        guard let bytes = CGPDFStreamCopyData(stream, &format), format == .raw else { throw Invalid.structure }
        return bytes as Data
    }
    static func appearance(_ node: CGPDFDictionaryRef) throws -> Data? {
        try normal(node).map { try decoded($0) }
    }
}
