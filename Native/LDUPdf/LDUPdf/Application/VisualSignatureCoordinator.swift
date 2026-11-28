import Foundation
import Security

@MainActor protocol VisualSignatureStore {
    func list() throws -> [UUID]
    func load(_ assetID: UUID) throws -> ReviewVisualMark
    func insert(_ mark: ReviewVisualMark, assetID: UUID) throws
    func delete(_ assetID: UUID) throws
}

@MainActor struct KeychainVisualSignatureStore: VisualSignatureStore {
    nonisolated enum StoreError: Error {
        case unavailable, missingMark, invalidItem
    }

    private func query(assetID: UUID? = nil) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.lad75020.LDUPdf.visual-signatures",
            kSecAttrSynchronizable as String: false,
            kSecUseDataProtectionKeychain as String: true
        ]
        if let assetID { query[kSecAttrAccount as String] = assetID.uuidString }
        return query
    }

    func list() throws -> [UUID] {
        var request = query()
        request[kSecMatchLimit as String] = kSecMatchLimitAll
        request[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        switch SecItemCopyMatching(request as CFDictionary, &result) {
        case errSecItemNotFound: return []
        case errSecSuccess:
            guard let items = result as? [[String: Any]] else { throw StoreError.invalidItem }
            return items.compactMap { item in
                (item[kSecAttrAccount as String] as? String).flatMap(UUID.init(uuidString:))
            }.sorted { $0.uuidString < $1.uuidString }
        default: throw StoreError.unavailable
        }
    }

    func load(_ assetID: UUID) throws -> ReviewVisualMark {
        var request = query(assetID: assetID)
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        switch SecItemCopyMatching(request as CFDictionary, &result) {
        case errSecItemNotFound: throw StoreError.missingMark
        case errSecSuccess:
            guard let data = result as? Data,
                  let mark = try? JSONDecoder().decode(ReviewVisualMark.self, from: data) else {
                throw StoreError.invalidItem
            }
            return mark
        default: throw StoreError.unavailable
        }
    }

    func insert(_ mark: ReviewVisualMark, assetID: UUID) throws {
        try mark.validate()
        var request = query(assetID: assetID)
        request[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        request[kSecValueData as String] = try JSONEncoder().encode(mark)
        guard SecItemAdd(request as CFDictionary, nil) == errSecSuccess else { throw StoreError.unavailable }
    }

    func delete(_ assetID: UUID) throws {
        switch SecItemDelete(query(assetID: assetID) as CFDictionary) {
        case errSecSuccess, errSecItemNotFound: return
        default: throw StoreError.unavailable
        }
    }
}

@MainActor final class VisualSignatureCoordinator {
    nonisolated enum Selection: Equatable, Sendable {
        case current, retained(UUID)
    }

    nonisolated enum Destination: Sendable {
        case page(pageID: PageID, bounds: PDFRect)
        case field
    }

    nonisolated enum PlacementError: Error, Equatable {
        case missingCurrentMark, fieldPlacementUnavailable, retainedMarkUnavailable
    }

    nonisolated struct Placement: Sendable {
        let signature: VisualSignature
        let request: OperationRequest

        fileprivate init(signature: VisualSignature, request: OperationRequest) {
            self.signature = signature
            self.request = request
        }
    }

    typealias Executor = @MainActor (OperationRequest, SignatureInvalidationConsent?) async throws -> ReviewCommitResult

    static let supportedTypedFonts = ["Helvetica"]
    static let visualMarkLabel = "Visual signature"
    static let placedMessage = "Visual signature placed"
    static let disclosure = "Visual signature — not a certified digital signature"
    static let fieldPlacementUnavailableMessage = "Placing a visual signature in a form field is unavailable."

    private let store: any VisualSignatureStore
    private let execute: Executor
    private let formsPlacement: Bool
    private(set) var current: VisualSignatureValue?
    private(set) var selection: Selection = .current
    private(set) var currentRetainedID: UUID?

    init(store: any VisualSignatureStore, formsPlacement: Bool = false, execute: @escaping Executor) {
        self.store = store
        self.execute = execute
        self.formsPlacement = formsPlacement
    }

    convenience init(service: ReaderDocumentService, store: any VisualSignatureStore = KeychainVisualSignatureStore()) {
        self.init(store: store, formsPlacement: true) { request, consent in
            guard consent == nil else { throw OperationError(code: .fidelityRequiresReview) }
            guard case .review(let command) = request.command else { throw OperationError(code: .unsupportedContent) }
            let envelope = OperationRequest(operationID: request.operationID, sessionID: request.sessionID,
                expectedRevisionID: request.expectedRevisionID, command: .reader(command: .describe),
                idempotencyKey: request.idempotencyKey)
            guard case .reviewCommitted(let result) = try await service.perform(envelope, input: .review(command, [])) else {
                throw OperationError(code: .verificationFailed)
            }
            return result
        }
    }

    func createTyped(name: String, fontName: String) throws(OperationError) {
        guard Self.supportedTypedFonts.contains(fontName) else { throw OperationError(code: .unsupportedContent) }
        try setCurrent(.typed(text: name, fontName: fontName))
    }

    func createDrawn(strokes: [[PDFPoint]]) throws(OperationError) {
        try setCurrent(.drawn(strokes: strokes))
    }

    private func setCurrent(_ mark: ReviewVisualMark) throws(OperationError) {
        current = try VisualSignatureValue(mark: mark)
        selection = .current
        currentRetainedID = nil
    }

    func retainedMarkIDs() throws -> [UUID] { try store.list() }

    @discardableResult
    func select(_ selection: Selection) throws -> VisualSignatureValue {
        let value = try value(for: selection)
        self.selection = selection
        return value
    }

    func setCurrentRetention(_ optedIn: Bool) throws {
        if optedIn {
            guard currentRetainedID == nil else { return }
            guard let current else { throw PlacementError.missingCurrentMark }
            let assetID = UUID()
            try store.insert(current.mark, assetID: assetID)
            currentRetainedID = assetID
        } else if let currentRetainedID {
            try deleteRetainedMark(currentRetainedID)
        }
    }

    func deleteRetainedMark(_ assetID: UUID) throws {
        try store.delete(assetID)
        if currentRetainedID == assetID { currentRetainedID = nil }
        if selection == .retained(assetID) { selection = .current }
    }

    private func value(for selection: Selection) throws -> VisualSignatureValue {
        switch selection {
        case .current:
            guard let current else { throw PlacementError.missingCurrentMark }
            return current
        case .retained(let assetID):
            return try VisualSignatureValue(mark: store.load(assetID))
        }
    }

    func preparePlacement(sessionID: SessionID, revisionID: RevisionID, destination: Destination,
                          operationID: UUID = UUID()) throws -> Placement {
        guard case .page(let pageID, let bounds) = destination else { throw PlacementError.fieldPlacementUnavailable }
        let assetID: UUID?
        switch selection {
        case .current: assetID = currentRetainedID
        case .retained(let retainedID): assetID = retainedID
        }
        let signature = try VisualSignature(signatureID: UUID(), pageID: pageID, bounds: bounds,
            mark: value(for: selection).mark, reusePolicy: assetID.map { .encryptedOptIn(assetID: $0) } ?? .ephemeral)
        let command: ReviewCommand = formsPlacement
            ? .placeFormsVisualSignature(pageID: pageID, annotationID: signature.signatureID, bounds: bounds, mark: signature.mark)
            : .placeVisualSignature(pageID: pageID, annotationID: signature.signatureID, bounds: bounds, mark: signature.mark)
        try command.validate()
        let request = OperationRequest(operationID: operationID, sessionID: sessionID, expectedRevisionID: revisionID,
            command: .review(command: command), idempotencyKey: UUID())
        try request.validate()
        return Placement(signature: signature, request: request)
    }

    func placementWarning(for placement: Placement, inspection: PermissionInspection) throws(OperationError) -> SignatureInvalidationWarning? {
        try PermissionAuthorizer.warning(for: .annotate, request: placement.request, source: inspection.source, inspection: inspection)
    }

    func place(_ placement: Placement, inspection: PermissionInspection,
               consent: SignatureInvalidationConsent? = nil) async throws -> ReviewCommitResult {
        try PermissionAuthorizer.authorize(.annotate, request: placement.request, source: inspection.source,
            inspection: inspection, consent: consent)
        if case .encryptedOptIn(let assetID) = placement.signature.reusePolicy {
            guard (try? store.load(assetID)) == placement.signature.mark else { throw PlacementError.retainedMarkUnavailable }
        }
        return try await execute(placement.request, consent)
    }

    func certificateEvidence(for inspection: PermissionInspection) -> CertificateSignatureEvidence? {
        let status: CertificateSignatureStatus
        switch inspection.certificateSignatures {
        case .absent: return nil
        case .unknown: status = .unknown
        case .present: status = .present
        }
        return CertificateSignatureEvidence(revisionID: inspection.source.revision.revisionID, status: status)
    }
}
