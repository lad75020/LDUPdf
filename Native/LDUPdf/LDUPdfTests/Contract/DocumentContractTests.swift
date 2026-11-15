import Foundation
import Testing
@testable import LDUPdf

/// Behavioral RED preparation. No test expects the temporary placeholder error.
@Suite("T007 document value contract")
nonisolated struct DocumentContractTests {
    @Test func pageIdentityIsUUIDBasedAndRoundTrips() throws {
        #expect(ContractFixture.a != ContractFixture.b)
        #expect(PageID(rawValue: ContractFixture.a.rawValue) == ContractFixture.a)
        try expectRoundTrip(ContractFixture.a)
        try expectRoundTrip(ContractFixture.session)
        try expectRoundTrip(ContractFixture.revision)
    }

    @Test func uniqueManifestValidatesWithoutChangingIdentity() throws {
        let manifest = ContractFixture.manifest
        #expect(try manifest.validated() == manifest)
    }

    @Test func duplicateManifestIdentityIsRejected() {
        let manifest = PageManifest(pageIDs: [ContractFixture.a, ContractFixture.a])
        #expect(throws: OperationError(code: .unsupportedContent)) {
            try manifest.validated()
        }
    }

    @Test func reorderPreservesStableIDsAndLeavesInputUnchanged() throws {
        let original = ContractFixture.manifest
        let requested = [ContractFixture.c, ContractFixture.a, ContractFixture.b]
        let result = try original.reordered(to: requested)
        #expect(result.pageIDs == requested)
        #expect(Set(result.pageIDs) == Set(original.pageIDs))
        #expect(original.pageIDs == [ContractFixture.a, ContractFixture.b, ContractFixture.c])
    }

    @Test func reorderRejectsMissingRepeatedAndForeignIdentities() {
        let manifest = ContractFixture.manifest
        let invalidOrders: [[PageID]] = [
            [], [ContractFixture.a, ContractFixture.b],
            [ContractFixture.a, ContractFixture.a, ContractFixture.c],
            [ContractFixture.a, ContractFixture.b, ContractFixture.foreignPage]
        ]
        for order in invalidOrders {
            #expect(throws: OperationError(code: .revisionConflict)) {
                try manifest.reordered(to: order)
            }
        }
    }

    @Test(arguments: [0, 1, 3])
    func insertionAssignsFreshIDsToEveryOrderedOccurrence(index: Int) throws {
        let original = ContractFixture.manifest
        let range = OrderedPageRange(pageIDs: [ContractFixture.c, ContractFixture.a, ContractFixture.c])
        let result = try original.insertingCopies(of: range, at: index)
        let inserted = result.copies.map(\.insertedPageID)
        #expect(result.copies.map(\.sourcePageID) == range.pageIDs)
        #expect(inserted.count == 3)
        #expect(Set(inserted).count == 3)
        #expect(Set(inserted).isDisjoint(with: Set(original.pageIDs)))
        let expectedOrder = Array(original.pageIDs.prefix(index))
            + inserted + Array(original.pageIDs.dropFirst(index))
        #expect(result.manifest.pageIDs == expectedOrder)
        #expect(original == ContractFixture.manifest)

        let second = try original.insertingCopies(of: range, at: index)
        #expect(Set(inserted).isDisjoint(with: Set(second.copies.map(\.insertedPageID))))
    }

    @Test(arguments: [-1, 4])
    func insertionRejectsOutOfBoundsPosition(index: Int) {
        #expect(throws: OperationError(code: .unsupportedContent)) {
            try ContractFixture.manifest.insertingCopies(
                of: OrderedPageRange(pageIDs: [ContractFixture.a]), at: index
            )
        }
    }

    @Test func insertionRejectsEmptyOrForeignRange() {
        #expect(throws: OperationError(code: .unsupportedContent)) {
            try ContractFixture.manifest.insertingCopies(of: OrderedPageRange(pageIDs: []), at: 0)
        }
        #expect(throws: OperationError(code: .revisionConflict)) {
            try ContractFixture.manifest.insertingCopies(
                of: OrderedPageRange(pageIDs: [ContractFixture.foreignPage]), at: 0
            )
        }
    }

    @Test func orderedRangePreservesDuplicatesAndCallerOrder() throws {
        let ids = [ContractFixture.c, ContractFixture.a, ContractFixture.c, ContractFixture.b]
        let range = OrderedPageRange(pageIDs: ids)
        let validated = try range.validated(in: ContractFixture.manifest)
        #expect(validated.pageIDs == ids)
        try expectRoundTrip(validated)
        let singleton = OrderedPageRange(pageIDs: [ContractFixture.b])
        #expect(try singleton.validated(in: ContractFixture.manifest) == singleton)
    }

    @Test func orderedRangeRejectsEmptyOrNonmemberIDs() {
        #expect(throws: OperationError(code: .unsupportedContent)) {
            try OrderedPageRange(pageIDs: []).validated(in: ContractFixture.manifest)
        }
        #expect(throws: OperationError(code: .revisionConflict)) {
            try OrderedPageRange(pageIDs: [ContractFixture.b, ContractFixture.foreignPage])
                .validated(in: ContractFixture.manifest)
        }
    }

    @Test(arguments: [0, 90, 180, 270])
    func positiveFiniteGeometryRetainsPDFCoordinates(rotation: Int) throws {
        let media = PDFRect(x: -40, y: -30, width: 640, height: 830)
        let crop = PDFRect(x: -20, y: -10, width: 500, height: 700)
        let geometry = PageGeometry(mediaBox: media, cropBox: crop, rotationDegrees: rotation)
        #expect(try geometry.validated() == geometry)
        try expectRoundTrip(geometry)
    }

    @Test func quarterTurnRotationsNormalize() throws {
        for (raw, normalized) in [(-90, 270), (450, 90), (-720, 0), (360, 0)] {
            let result = try ContractFixture.geometry(rotation: raw).validated()
            #expect(result.rotationDegrees == normalized)
        }
    }

    @Test(arguments: [1, 45, -45])
    func nonQuarterTurnRotationIsRejected(rotation: Int) {
        #expect(throws: OperationError(code: .unsupportedContent)) {
            try ContractFixture.geometry(rotation: rotation).validated()
        }
    }

    @Test(arguments: [0.0, -1.0])
    func nonpositiveBoxExtentIsRejected(extent: Double) {
        let boxes = [
            PDFRect(x: 0, y: 0, width: extent, height: 10),
            PDFRect(x: 0, y: 0, width: 10, height: extent)
        ]
        expectInvalidBoxes(boxes)
    }

    @Test(arguments: [Double.nan, Double.infinity, -Double.infinity])
    func everyBoxComponentMustBeFinite(component: Double) {
        expectInvalidBoxes([
            PDFRect(x: component, y: 0, width: 10, height: 10),
            PDFRect(x: 0, y: component, width: 10, height: 10),
            PDFRect(x: 0, y: 0, width: component, height: 10),
            PDFRect(x: 0, y: 0, width: 10, height: component)
        ])
    }

    @Test func overflowingBoxEndpointsAreRejected() {
        expectInvalidBoxes([
            PDFRect(x: .greatestFiniteMagnitude, y: 0, width: .greatestFiniteMagnitude, height: 1),
            PDFRect(x: 0, y: .greatestFiniteMagnitude, width: 1, height: .greatestFiniteMagnitude)
        ])
    }

    @Test func exactSelectionContextIsAccepted() throws {
        try ContractFixture.token.validate(in: ContractFixture.context)
    }

    @Test func selectionRejectsEachIdentityMismatchIndependently() {
        let page = PageContentIdentity(pageID: ContractFixture.a, contentFingerprint: ContractFixture.fingerprint)
        let contexts = [
            SelectionContext(sessionID: ContractFixture.otherSession, revisionID: ContractFixture.revision, pages: [page]),
            SelectionContext(sessionID: ContractFixture.session, revisionID: ContractFixture.otherRevision, pages: [page]),
            SelectionContext(sessionID: ContractFixture.session, revisionID: ContractFixture.revision, pages: [
                PageContentIdentity(pageID: ContractFixture.b, contentFingerprint: ContractFixture.fingerprint)
            ]),
            SelectionContext(sessionID: ContractFixture.session, revisionID: ContractFixture.revision, pages: [
                PageContentIdentity(pageID: ContractFixture.a, contentFingerprint: String(repeating: "b", count: 64))
            ]),
            SelectionContext(sessionID: ContractFixture.session, revisionID: ContractFixture.revision, pages: [])
        ]
        for context in contexts {
            #expect(throws: OperationError(code: .revisionConflict)) {
                try ContractFixture.token.validate(in: context)
            }
        }
    }

    @Test func replacedPageCannotReuseSelectionEvenWithIdenticalContent() {
        let replacement = SelectionContext(
            sessionID: ContractFixture.session, revisionID: ContractFixture.revision,
            pages: [PageContentIdentity(pageID: ContractFixture.foreignPage, contentFingerprint: ContractFixture.fingerprint)]
        )
        #expect(throws: OperationError(code: .revisionConflict)) {
            try ContractFixture.token.validate(in: replacement)
        }
    }

    @Test func reorderingDoesNotInvalidateAnOtherwiseExactToken() throws {
        let reorderedContext = SelectionContext(
            sessionID: ContractFixture.session, revisionID: ContractFixture.revision,
            pages: [
                PageContentIdentity(pageID: ContractFixture.b, contentFingerprint: String(repeating: "b", count: 64)),
                PageContentIdentity(pageID: ContractFixture.a, contentFingerprint: ContractFixture.fingerprint)
            ]
        )
        // Context list order changes here, not the revision; a new revision is always stale.
        try ContractFixture.token.validate(in: reorderedContext)
    }

    @Test(arguments: [Double.nan, Double.infinity, -Double.infinity])
    func selectionQuadsMustBeFinite(component: Double) {
        let token = SelectionToken(
            sessionID: ContractFixture.session, revisionID: ContractFixture.revision, pageID: ContractFixture.a,
            engineObjectLocator: "object:7", boundingQuads: [PDFQuad(
                lowerLeft: PDFPoint(x: component, y: 1), lowerRight: PDFPoint(x: 2, y: 1),
                upperRight: PDFPoint(x: 2, y: 2), upperLeft: PDFPoint(x: 1, y: 2)
            )], contentFingerprint: ContractFixture.fingerprint
        )
        #expect(throws: OperationError(code: .unsupportedContent)) {
            try token.validate(in: ContractFixture.context)
        }
    }

    @Test(arguments: AuthenticatedRole.allCases, PermissionAction.allCases)
    func lockedDocumentDeniesEveryRoleAndAction(role: AuthenticatedRole, action: PermissionAction) {
        let snapshot = ContractFixture.permissions(role: role, encrypted: true, locked: true)
        #expect(throws: OperationError(code: .passwordRequired)) {
            try snapshot.authorize(action)
        }
    }

    @Test(arguments: PermissionAction.allCases)
    func encryptedReadableSnapshotRequiresAuthentication(action: PermissionAction) {
        let snapshot = ContractFixture.permissions(role: .none, encrypted: true)
        #expect(throws: OperationError(code: .authenticationFailed)) {
            try snapshot.authorize(action)
        }
    }

    @Test(arguments: AuthenticatedRole.allCases)
    func readableRolesCanUseExplicitlyAllowedFlags(role: AuthenticatedRole) throws {
        let snapshot = ContractFixture.permissions(role: role)
        for action in PermissionAction.allCases where action != .removeProtection {
            try snapshot.authorize(action)
        }
    }

    @Test(arguments: AuthenticatedRole.allCases)
    func noRoleBypassesAnyDeniedEffectiveFlag(role: AuthenticatedRole) {
        for action in PermissionAction.allCases where action != .removeProtection {
            let snapshot = ContractFixture.permissions(
                role: role,
                canCopy: ![.copy, .extract, .convert].contains(action),
                canEdit: action != .edit, canAnnotate: action != .annotate,
                canFill: action != .fill, canSign: action != .sign, canPrint: action != .print
            )
            #expect(throws: OperationError(code: .permissionDenied)) {
                try snapshot.authorize(action)
            }
        }
    }

    @Test func unrelatedDeniedFlagsDoNotPreventAnAllowedAction() throws {
        let cases: [(PermissionSnapshot, [PermissionAction])] = [
            (ContractFixture.permissions(canCopy: true, canEdit: false, canAnnotate: false, canFill: false, canSign: false, canPrint: false), [.copy, .extract, .convert]),
            (ContractFixture.permissions(canCopy: false, canEdit: true, canAnnotate: false, canFill: false, canSign: false, canPrint: false), [.edit]),
            (ContractFixture.permissions(canCopy: false, canEdit: false, canAnnotate: true, canFill: false, canSign: false, canPrint: false), [.annotate]),
            (ContractFixture.permissions(canCopy: false, canEdit: false, canAnnotate: false, canFill: true, canSign: false, canPrint: false), [.fill]),
            (ContractFixture.permissions(canCopy: false, canEdit: false, canAnnotate: false, canFill: false, canSign: true, canPrint: false), [.sign]),
            (ContractFixture.permissions(canCopy: false, canEdit: false, canAnnotate: false, canFill: false, canSign: false, canPrint: true), [.print])
        ]
        for (snapshot, actions) in cases {
            for action in actions { try snapshot.authorize(action) }
        }
    }

    @Test(arguments: [AuthenticatedRole.none, .user])
    func removalOfProtectionRequiresOwnerRole(role: AuthenticatedRole) {
        #expect(throws: OperationError(code: .permissionDenied)) {
            try ContractFixture.permissions(role: role).authorize(.removeProtection)
        }
    }

    @Test func authenticatedOwnerCanRequestProtectionRemoval() throws {
        try ContractFixture.permissions(role: .owner).authorize(.removeProtection)
    }

    @Test func errorVocabularyMatchesTheCompleteDataModelExactly() throws {
        let expected: Set<String> = [
            "invalidPDF", "passwordRequired", "authenticationFailed", "permissionDenied", "accessRevoked",
            "sourceChanged", "revisionConflict", "unsupportedContent", "unsupportedFormat", "providerUnavailable",
            "providerUnqualified", "languageUnsupported", "fidelityRequiresReview", "verificationFailed", "diskFull",
            "destinationUnavailable", "nameCollision", "resourceLimit", "workerCrashed", "cancelled", "recoveryRequired"
        ]
        #expect(OperationErrorCode.allCases.count == 21)
        #expect(Set(OperationErrorCode.allCases.map(\.rawValue)) == expected)
        for rawValue in expected {
            let data = try JSONEncoder().encode(rawValue)
            let code = try JSONDecoder().decode(OperationErrorCode.self, from: data)
            #expect(code.rawValue == rawValue)
            let error = OperationError(code: code)
            try expectRoundTrip(error)
            let object = try jsonObject(JSONEncoder().encode(error))
            #expect(Set(object.keys) == ["code"])
            #expect(object["code"] as? String == rawValue)
        }
    }

    @Test func unknownErrorCodeCannotDecode() {
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(OperationError.self, from: Data(#"{"code":"unknownFutureError"}"#.utf8))
        }
    }

    @Test func knownV1FixtureDecodesWithExactOrderedPayload() throws {
        let decoded = try JSONDecoder().decode(OperationRequest.self, from: Data(ContractFixture.v1JSON.utf8))
        #expect(decoded == ContractFixture.request)
        #expect(decoded.schemaVersion == 1)
    }

    @Test func requestEncodingHasExplicitVersionAndOnlyDeclaredValueFields() throws {
        #expect(OperationRequest.currentSchemaVersion == 1)
        let object = try jsonObject(JSONEncoder().encode(ContractFixture.request))
        #expect(Set(object.keys) == Set(ContractFixture.requestKeys))
        #expect(object["schemaVersion"] as? Int == 1)
        let command = try #require(object["command"] as? [String: Any])
        #expect(Set(command.keys) == ["extractPages"])
        let payload = try #require(command["extractPages"] as? [String: Any])
        #expect(Set(payload.keys) == ["range"])
        let range = try #require(payload["range"] as? [String: Any])
        #expect(Set(range.keys) == ["pageIDs"])
        let ids = try #require(range["pageIDs"] as? [[String: Any]])
        #expect(ids.count == 3)
        for id in ids { #expect(Set(id.keys) == ["rawValue"]) }
        #expect(ids.compactMap { $0["rawValue"] as? String } == [
            ContractFixture.b.rawValue.uuidString, ContractFixture.a.rawValue.uuidString, ContractFixture.b.rawValue.uuidString
        ])
    }

    @Test(arguments: [0, -1, 2, Int.max])
    func unsupportedSchemasFailClosedWithoutImplicitMigration(version: Int) throws {
        var object = try v1Object()
        object["schemaVersion"] = version
        let data = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: OperationError(code: .unsupportedFormat)) {
            try JSONDecoder().decode(OperationRequest.self, from: data)
        }
    }

    @Test(arguments: ContractFixture.requestKeys)
    func everyRequiredEnvelopeFieldMustBePresent(key: String) throws {
        var object = try v1Object()
        object.removeValue(forKey: key)
        let data = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(OperationRequest.self, from: data)
        }
    }

    @Test(arguments: ContractFixture.requestKeys)
    func requiredEnvelopeFieldsCannotBeNull(key: String) throws {
        var object = try v1Object()
        object[key] = NSNull()
        let data = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(OperationRequest.self, from: data)
        }
    }

    @Test func malformedFieldTypesUUIDsAndCommandTagsAreRejected() throws {
        let mutations: [(String, Any)] = [
            ("schemaVersion", "1"), ("schemaVersion", 1.5), ("schemaVersion", true),
            ("operationID", "invalid-uuid"), ("idempotencyKey", 7),
            ("sessionID", ["rawValue": "invalid-uuid"]), ("expectedRevisionID", [:] as [String: String]),
            ("command", ["futureCommand": [:] as [String: String]]), ("command", [:] as [String: String]),
            ("command", ["extractPages": ["range": ["pageIDs": [["rawValue": "invalid-uuid"]]]]])
        ]
        for (key, value) in mutations {
            var object = try v1Object()
            object[key] = value
            let data = try JSONSerialization.data(withJSONObject: object)
            #expect(throws: DecodingError.self) {
                try JSONDecoder().decode(OperationRequest.self, from: data)
            }
        }
    }

    @Test func decodingCannotAdmitAnEmptyOrderedRange() throws {
        var object = try v1Object()
        object["command"] = ["extractPages": ["range": ["pageIDs": [] as [String]]]]
        let data = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: OperationError(code: .unsupportedContent)) {
            try JSONDecoder().decode(OperationRequest.self, from: data)
        }
    }

    @Test func missingNestedSelectionFieldIsRejected() throws {
        let request = ContractFixture.selectionRequest
        var object = try jsonObject(JSONEncoder().encode(request))
        var command = try #require(object["command"] as? [String: Any])
        var payload = try #require(command["inspectSelection"] as? [String: Any])
        var token = try #require(payload["token"] as? [String: Any])
        token.removeValue(forKey: "contentFingerprint")
        payload["token"] = token
        command["inspectSelection"] = payload
        object["command"] = command
        let data = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(OperationRequest.self, from: data)
        }
    }

    @Test func requestRejectsUnknownFieldsAtEveryAdmittedLayer() throws {
        for path in [[], ["sessionID"], ["expectedRevisionID"], ["command"],
                     ["command", "extractPages"], ["command", "extractPages", "range"]] {
            let object = try addingUnexpectedField(to: v1Object(), at: path)
            let bytes = try JSONSerialization.data(withJSONObject: object)
            #expect(throws: DecodingError.self) { try JSONDecoder().decode(OperationRequest.self, from: bytes) }
        }
        let selection = try jsonObject(JSONEncoder().encode(ContractFixture.selectionRequest))
        let tokenPath = ["command", "inspectSelection", "token"]
        for path in [tokenPath, ["command", "inspectSelection"], tokenPath + ["sessionID"],
                     tokenPath + ["revisionID"], tokenPath + ["pageID"]] {
            let object = try addingUnexpectedField(to: selection, at: path)
            let bytes = try JSONSerialization.data(withJSONObject: object)
            #expect(throws: DecodingError.self) { try JSONDecoder().decode(OperationRequest.self, from: bytes) }
        }
    }

    @Test func malformedJSONIsRejected() {
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(OperationRequest.self, from: Data("{".utf8))
        }
    }

    @Test func messagesAndTheirNestedValuesRoundTripWithoutFrameworkHandles() throws {
        try expectRoundTrip(ContractFixture.manifest)
        try expectRoundTrip(OrderedPageRange(pageIDs: [ContractFixture.b, ContractFixture.a, ContractFixture.b]))
        try expectRoundTrip(ContractFixture.geometry())
        try expectRoundTrip(ContractFixture.token)
        try expectRoundTrip(ContractFixture.context)
        try expectRoundTrip(ContractFixture.permissions())
        try expectRoundTrip(PageInsertion(
            manifest: PageManifest(pageIDs: [ContractFixture.a, ContractFixture.foreignPage]),
            copies: [PageCopyIdentity(sourcePageID: ContractFixture.a, insertedPageID: ContractFixture.foreignPage)]
        ))
        try expectRoundTrip(ContractFixture.request)
        try expectRoundTrip(ContractFixture.selectionRequest)
    }

    @Test func selectionWireShapeContainsOnlyDeclaredValuePayload() throws {
        let object = try jsonObject(JSONEncoder().encode(ContractFixture.token))
        #expect(Set(object.keys) == [
            "sessionID", "revisionID", "pageID", "engineObjectLocator", "boundingQuads", "contentFingerprint"
        ])
        #expect(object["engineObjectLocator"] as? String == "object:7")
        #expect(object["contentFingerprint"] as? String == ContractFixture.fingerprint)
        let quads = try #require(object["boundingQuads"] as? [[String: Any]])
        #expect(quads.count == 1)
        for quad in quads {
            #expect(Set(quad.keys) == ["lowerLeft", "lowerRight", "upperRight", "upperLeft"])
            for value in quad.values {
                let point = try #require(value as? [String: Any])
                #expect(Set(point.keys) == ["x", "y"])
                #expect(point["x"] is NSNumber)
                #expect(point["y"] is NSNumber)
            }
        }
    }

    @Test func boundaryTypesSatisfyCodableAndSendableAtCompileTime() {
        requireBoundaryValue(SessionID.self)
        requireBoundaryValue(RevisionID.self)
        requireBoundaryValue(PageID.self)
        requireBoundaryValue(PDFPoint.self)
        requireBoundaryValue(PDFRect.self)
        requireBoundaryValue(PDFQuad.self)
        requireBoundaryValue(PageGeometry.self)
        requireBoundaryValue(PageManifest.self)
        requireBoundaryValue(PageCopyIdentity.self)
        requireBoundaryValue(PageInsertion.self)
        requireBoundaryValue(OrderedPageRange.self)
        requireBoundaryValue(PageContentIdentity.self)
        requireBoundaryValue(SelectionContext.self)
        requireBoundaryValue(SelectionToken.self)
        requireBoundaryValue(AuthenticatedRole.self)
        requireBoundaryValue(PermissionAction.self)
        requireBoundaryValue(PermissionSnapshot.self)
        requireBoundaryValue(DocumentCommand.self)
        requireBoundaryValue(OperationRequest.self)
        requireBoundaryValue(OperationErrorCode.self)
        requireBoundaryValue(OperationError.self)
    }

    private func expectInvalidBoxes(_ boxes: [PDFRect]) {
        let valid = ContractFixture.geometry()
        for box in boxes {
            for geometry in [
                PageGeometry(mediaBox: box, cropBox: valid.cropBox, rotationDegrees: 0),
                PageGeometry(mediaBox: valid.mediaBox, cropBox: box, rotationDegrees: 0)
            ] {
                #expect(throws: OperationError(code: .unsupportedContent)) {
                    try geometry.validated()
                }
            }
        }
    }

    private func requireBoundaryValue<Value: Codable & Sendable>(_ type: Value.Type) {}

    private func expectRoundTrip<Value: Codable & Sendable & Equatable>(_ value: Value) throws {
        let data = try JSONEncoder().encode(value)
        let decoded = try JSONDecoder().decode(Value.self, from: data)
        #expect(decoded == value)
    }

    private func jsonObject(_ data: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func addingUnexpectedField(to object: [String: Any], at path: [String]) throws -> [String: Any] {
        var copy = object
        if let key = path.first {
            let child = try #require(copy[key] as? [String: Any])
            copy[key] = try addingUnexpectedField(to: child, at: Array(path.dropFirst()))
        } else {
            copy["futureExecutionSemantics"] = "UNRECOGNIZED_SYNTHETIC_POLICY"
        }
        return copy
    }

    private func v1Object() throws -> [String: Any] {
        try jsonObject(Data(ContractFixture.v1JSON.utf8))
    }
}

private nonisolated enum ContractFixture {
    static let session = SessionID(rawValue: uuid("10000000-0000-0000-0000-000000000001"))
    static let otherSession = SessionID(rawValue: uuid("10000000-0000-0000-0000-000000000002"))
    static let revision = RevisionID(rawValue: uuid("20000000-0000-0000-0000-000000000001"))
    static let otherRevision = RevisionID(rawValue: uuid("20000000-0000-0000-0000-000000000002"))
    static let a = PageID(rawValue: uuid("30000000-0000-0000-0000-000000000001"))
    static let b = PageID(rawValue: uuid("30000000-0000-0000-0000-000000000002"))
    static let c = PageID(rawValue: uuid("30000000-0000-0000-0000-000000000003"))
    static let foreignPage = PageID(rawValue: uuid("30000000-0000-0000-0000-000000000004"))
    static let fingerprint = String(repeating: "a", count: 64)
    static let manifest = PageManifest(pageIDs: [a, b, c])
    static let quad = PDFQuad(
        lowerLeft: PDFPoint(x: 10, y: 20), lowerRight: PDFPoint(x: 30, y: 20),
        upperRight: PDFPoint(x: 30, y: 40), upperLeft: PDFPoint(x: 10, y: 40)
    )
    static let token = SelectionToken(
        sessionID: session, revisionID: revision, pageID: a,
        engineObjectLocator: "object:7", boundingQuads: [quad], contentFingerprint: fingerprint
    )
    static let context = SelectionContext(
        sessionID: session, revisionID: revision,
        pages: [PageContentIdentity(pageID: a, contentFingerprint: fingerprint)]
    )
    static let request = OperationRequest(
        operationID: uuid("40000000-0000-0000-0000-000000000001"),
        sessionID: session, expectedRevisionID: revision,
        command: .extractPages(range: OrderedPageRange(pageIDs: [b, a, b])),
        idempotencyKey: uuid("50000000-0000-0000-0000-000000000001")
    )
    static let selectionRequest = OperationRequest(
        operationID: uuid("40000000-0000-0000-0000-000000000002"),
        sessionID: session, expectedRevisionID: revision,
        command: .inspectSelection(token: token),
        idempotencyKey: uuid("50000000-0000-0000-0000-000000000002")
    )
    static let requestKeys = ["schemaVersion", "operationID", "sessionID", "expectedRevisionID", "command", "idempotencyKey"]

    // Independent wire fixture; not generated by the production encoder.
    static let v1JSON = #"""
    {
      "schemaVersion": 1,
      "operationID": "40000000-0000-0000-0000-000000000001",
      "sessionID": {"rawValue": "10000000-0000-0000-0000-000000000001"},
      "expectedRevisionID": {"rawValue": "20000000-0000-0000-0000-000000000001"},
      "command": {"extractPages": {"range": {"pageIDs": [
        {"rawValue": "30000000-0000-0000-0000-000000000002"},
        {"rawValue": "30000000-0000-0000-0000-000000000001"},
        {"rawValue": "30000000-0000-0000-0000-000000000002"}
      ]}}},
      "idempotencyKey": "50000000-0000-0000-0000-000000000001"
    }
    """#

    static func geometry(rotation: Int = 0) -> PageGeometry {
        PageGeometry(
            mediaBox: PDFRect(x: 0, y: 0, width: 612, height: 792),
            cropBox: PDFRect(x: 10, y: 20, width: 580, height: 740), rotationDegrees: rotation
        )
    }

    static func permissions(
        role: AuthenticatedRole = .user, encrypted: Bool? = nil, locked: Bool = false,
        canCopy: Bool = true, canEdit: Bool = true, canAnnotate: Bool = true,
        canFill: Bool = true, canSign: Bool = true, canPrint: Bool = true
    ) -> PermissionSnapshot {
        PermissionSnapshot(
            encrypted: encrypted ?? (role != .none), locked: locked, authenticatedRole: role,
            canCopy: canCopy, canEdit: canEdit, canAnnotate: canAnnotate,
            canFill: canFill, canSign: canSign, canPrint: canPrint
        )
    }

    private static func uuid(_ literal: String) -> UUID {
        // Fixed synthetic literals only, never runtime document input.
        UUID(uuidString: literal)!
    }
}
