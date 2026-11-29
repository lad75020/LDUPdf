import CoreGraphics
import CryptoKit
import Foundation
import PDFKit

/// Apply-only authoring on the worker lane. Only verified bytes and source
/// inspection facts leave this adapter.
nonisolated enum ProtectionService {
    private struct Credentials {
        let user: EphemeralPDFCredential
        let owner: EphemeralPDFCredential

        init(_ wire: Data?) throws {
            guard let wire else { throw OperationError(code: .passwordRequired) }
            guard (7...69).contains(wire.count) else { throw OperationError(code: .unsupportedContent) }
            let bytes = Array(wire)
            let userLength = Int(bytes[3]), ownerLength = Int(bytes[4])
            guard bytes.starts(with: [0x00, 0x41, 0x01]),
                  (1...32).contains(userLength), (1...32).contains(ownerLength),
                  5 + userLength + ownerLength == bytes.count else {
                throw OperationError(code: .unsupportedContent)
            }
            let userBytes = Data(bytes[5..<(5 + userLength)])
            let ownerBytes = Data(bytes[(5 + userLength)...])
            guard userBytes != ownerBytes else { throw OperationError(code: .unsupportedContent) }
            user = try EphemeralPDFCredential(wireBytes: userBytes)
            owner = try EphemeralPDFCredential(wireBytes: ownerBytes)
        }
    }

    static func apply(_ bytes: Data, request: FoundationStageRequest, restrictions: ProtectionUsageRestrictions,
                      credential: Data?, safePoint: () throws -> Void) throws -> (Data, FoundationStageInspection) {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        let passwords = try Credentials(credential)
        let access = try authoredAccess(restrictions)
        try safePoint()
        guard let plain = PDFDocument(data: bytes) else { throw OperationError(code: .invalidPDF) }
        let original = try openCG(bytes)
        guard !plain.isEncrypted, !plain.isLocked, !original.isEncrypted, original.isUnlocked else {
            throw OperationError(code: .unsupportedContent)
        }
        let inspection = try inspectPlain(bytes, document: plain, request: request)
        try PermissionAuthorizer.authorizeProtectionApply(request: request.transport.operation,
            source: request.transport.sources[0], inspection: inspection.policy)
        let before = try retainedInventory(bytes, document: original, credential: nil,
            relationshipRefusal: .unsupportedContent, safePoint: safePoint)
        try safePoint()

        let output = passwords.user.withPassword { user in
            passwords.owner.withPassword { owner in
                plain.dataRepresentation(options: [
                    PDFDocumentWriteOption.userPasswordOption.rawValue: user,
                    PDFDocumentWriteOption.ownerPasswordOption.rawValue: owner,
                    PDFDocumentWriteOption.accessPermissionsOption.rawValue: NSNumber(value: access)
                ])
            }
        }
        guard let output, !output.isEmpty else { throw OperationError(code: .verificationFailed) }
        guard output.count <= request.transport.stage.byteLimit else { throw OperationError(code: .resourceLimit) }
        try safePoint()

        let ownerDocument = try verifyProtection(output, passwords: passwords,
            access: access, expectedPages: inspection.pageCount)
        try safePoint()
        let after = try retainedInventory(output, document: ownerDocument, credential: passwords.owner,
            relationshipRefusal: .fidelityRequiresReview, safePoint: safePoint)
        guard before.graph == after.graph, before.attributes == after.attributes, before.pages == after.pages,
              before.retainedPages == after.retainedPages,
              before.identifier == nil || before.identifier == after.identifier else {
            throw OperationError(code: .fidelityRequiresReview)
        }
        try safePoint()
        return (output, inspection)
    }

    private static func authoredAccess(_ restrictions: ProtectionUsageRestrictions) throws -> UInt32 {
        try restrictions.requireRepresentableApplyRights()
        let printing: UInt32 = restrictions.canPrint ? 0x03 : 0
        let copying: UInt32 = restrictions.canCopy ? 0x10 : 0
        return printing | copying
    }

    private static func inspectPlain(_ bytes: Data, document: PDFDocument,
                                     request: FoundationStageRequest) throws -> FoundationStageInspection {
        let facts = try LDUPdfNativeStage.inspect(bytes, password: nil)
        guard let count = facts["pageCount"] as? NSNumber, count.intValue == document.pageCount,
              let security = facts["securityRevision"] as? NSNumber,
              let flags = facts["authoredPermissions"] as? NSNumber,
              let signatures = facts["signatureCount"] as? NSNumber,
              let certification = facts["certificationPermissions"] as? [NSNumber] else {
            throw OperationError(code: .verificationFailed)
        }
        let role: AuthenticatedRole
        switch document.permissionsStatus {
        case .none: role = .none
        case .user: role = .user
        case .owner: role = .owner
        @unknown default: throw OperationError(code: .verificationFailed)
        }
        let permissions = PermissionSnapshot(encrypted: document.isEncrypted, locked: document.isLocked, authenticatedRole: role,
            canCopy: document.allowsCopying, canEdit: document.allowsDocumentChanges, canAnnotate: document.allowsCommenting,
            canFill: document.allowsFormFieldEntry, canSign: document.allowsFormFieldEntry, canPrint: document.allowsPrinting)
        let inspection = FoundationStageInspection(source: request.transport.sources[0], permissions: permissions,
            securityRevision: security.intValue, authoredPermissions: flags.uint32Value, signatureCount: signatures.intValue,
            certificationPermissions: certification.map(\.uint32Value), pageCount: count.intValue)
        try inspection.validateProtectionInput(for: request)
        return inspection
    }

    private static func openCG(_ bytes: Data) throws -> CGPDFDocument {
        guard let provider = CGDataProvider(data: bytes as CFData), let document = CGPDFDocument(provider) else {
            throw OperationError(code: .invalidPDF)
        }
        return document
    }

    private static func verifyProtection(_ bytes: Data, passwords: Credentials, access: UInt32,
                                         expectedPages: Int) throws -> CGPDFDocument {
        let wrong = ["t077-probe-a", "t077-probe-b", "t077-probe-c"].first { probe in
            passwords.user.withBytes { $0 != Data(probe.utf8) } && passwords.owner.withBytes { $0 != Data(probe.utf8) }
        }
        guard let wrong, let locked = PDFDocument(data: bytes), locked.isEncrypted, locked.isLocked,
              !locked.unlock(withPassword: wrong), locked.isLocked else {
            throw OperationError(code: .verificationFailed)
        }
        for (credential, role) in [(passwords.user, PDFDocumentPermissions.user), (passwords.owner, .owner)] {
            guard let reopened = PDFDocument(data: bytes), reopened.isEncrypted, reopened.isLocked,
                  credential.withPassword({ reopened.unlock(withPassword: $0) }), !reopened.isLocked,
                  reopened.permissionsStatus == role, reopened.pageCount == expectedPages else {
                throw OperationError(code: .verificationFailed)
            }
        }

        let user = try openCG(bytes)
        // Both print qualities, changes, copy, comments and form entry.
        let checkedBits: UInt32 = 0xD7
        guard user.isEncrypted, !user.isUnlocked,
              passwords.user.withPassword({ $0.withCString { user.unlockWithPassword($0) } }), user.isUnlocked,
              user.numberOfPages == expectedPages, user.accessPermissions.rawValue & checkedBits == access else {
            throw OperationError(code: .verificationFailed)
        }
        let owner = try openCG(bytes)
        guard owner.isEncrypted, !owner.isUnlocked,
              passwords.owner.withPassword({ $0.withCString { owner.unlockWithPassword($0) } }), owner.isUnlocked,
              owner.numberOfPages == expectedPages else {
            throw OperationError(code: .verificationFailed)
        }
        return owner
    }

    private struct RetainedPage: Equatable {
        let geometry: [CGRect]
        let rotation: Int32
        let authoredBoxes: [[CGPDFReal]?]
        let authoredRotation: CGPDFInteger?
        let contents: SHA256.Digest?
    }
    private struct RetainedInventory {
        let graph: Data
        let attributes: NSDictionary
        let pages: [PDFKitStage.Page]
        let retainedPages: [RetainedPage]
        let identifier: [Data]?
    }

    private static func retainedInventory(_ bytes: Data, document: CGPDFDocument, credential: EphemeralPDFCredential?,
                                          relationshipRefusal: OperationErrorCode,
                                          safePoint: () throws -> Void) throws -> RetainedInventory {
        // Prove page ordinals and their backlinks on the same unlocked document
        // whose retained graph the bridge inventories.
        let pages = try retainedPages(document, relationshipRefusal: relationshipRefusal, safePoint: safePoint)
        try safePoint()
        let graph: Data
        do {
            graph = try LDUPdfNativeStage.applyPreservation(document, byteCount: UInt(bytes.count))
        } catch let error as NSError where error.domain == "LDUPdf.Stage" &&
            error.code == LDUPdfApplyInventoryError.unverifiedRelationship.rawValue {
            throw OperationError(code: relationshipRefusal)
        }
        try safePoint()
        let platform = try PDFKitStage.inventory(bytes, credential: credential)
        return RetainedInventory(graph: graph, attributes: platform.attributes, pages: platform.pages,
            retainedPages: pages, identifier: try identifiers(document))
    }

    private static func retainedPages(_ document: CGPDFDocument, relationshipRefusal: OperationErrorCode,
                                      safePoint: () throws -> Void) throws -> [RetainedPage] {
        let count = document.numberOfPages
        let boxes: [CGPDFBox] = [.mediaBox, .cropBox, .bleedBox, .trimBox, .artBox]
        let boxKeys = ["MediaBox", "CropBox", "BleedBox", "TrimBox", "ArtBox"]
        let allowedPageKeys = Set(boxKeys + ["Rotate", "Type", "Parent", "Contents", "Annots", "Resources"])
        var tree: CGPDFDictionaryRef?, kids: CGPDFArrayRef?, declaredCount: CGPDFInteger = 0
        guard (1...1_000).contains(count), let catalog = document.catalog,
              CGPDFDictionaryGetDictionary(catalog, "Pages", &tree), let tree,
              try PresentationReadback.keys(tree) == ["Type", "Kids", "Count"], isType(tree, "Pages"),
              CGPDFDictionaryGetInteger(tree, "Count", &declaredCount), declaredCount == count,
              CGPDFDictionaryGetArray(tree, "Kids", &kids), let kids, CGPDFArrayGetCount(kids) == count else {
            throw OperationError(code: relationshipRefusal)
        }
        var total = 0
        return try (1...count).map { index in
            try safePoint()
            var child: CGPDFDictionaryRef?, parent: CGPDFDictionaryRef?
            guard let page = document.page(at: index), let dictionary = page.dictionary,
                  CGPDFArrayGetDictionary(kids, index - 1, &child), child == dictionary,
                  CGPDFDictionaryGetDictionary(dictionary, "Parent", &parent), parent == tree, isType(dictionary, "Page") else {
                throw OperationError(code: relationshipRefusal)
            }
            let keys = try PresentationReadback.keys(dictionary)
            guard keys.isSubset(of: allowedPageKeys) else {
                throw OperationError(code: .unsupportedContent)
            }
            for key in ["Annots", "Resources"] where keys.contains(key) {
                var value: CGPDFObjectRef?
                guard CGPDFDictionaryGetObject(dictionary, key, &value), value != nil else {
                    throw OperationError(code: relationshipRefusal)
                }
            }
            let authoredBoxes: [[CGPDFReal]?] = try boxKeys.map { key in
                guard keys.contains(key) else { return nil }
                var values: CGPDFArrayRef?
                guard CGPDFDictionaryGetArray(dictionary, key, &values), let values, CGPDFArrayGetCount(values) == 4 else {
                    throw OperationError(code: .unsupportedContent)
                }
                return try (0..<4).map { position in
                    var value: CGPDFReal = 0
                    guard CGPDFArrayGetNumber(values, position, &value), value.isFinite else {
                        throw OperationError(code: .unsupportedContent)
                    }
                    return value
                }
            }
            var rotation: CGPDFInteger = 0
            if keys.contains("Rotate") {
                guard CGPDFDictionaryGetInteger(dictionary, "Rotate", &rotation),
                      [0, 90, 180, 270].contains(rotation) else { throw OperationError(code: .unsupportedContent) }
            }
            let geometry = boxes.map { page.getBoxRect($0) }
            guard geometry.allSatisfy({ [$0.minX, $0.minY, $0.width, $0.height].allSatisfy(\.isFinite)
                && $0.width > 0 && $0.height > 0 }),
                  [0, 90, 180, 270].contains(page.rotationAngle) else {
                throw OperationError(code: .unsupportedContent)
            }
            var digest: SHA256.Digest?
            if keys.contains("Contents") {
                var stream: CGPDFStreamRef?
                var format = CGPDFDataFormat.raw
                guard CGPDFDictionaryGetStream(dictionary, "Contents", &stream), let stream,
                      let properties = CGPDFStreamGetDictionary(stream),
                      try PresentationReadback.keys(properties).isSubset(of: ["Length", "Filter", "DecodeParms"]),
                      let data = CGPDFStreamCopyData(stream, &format), format == .raw else {
                    throw OperationError(code: .unsupportedContent)
                }
                let size = CFDataGetLength(data)
                guard size <= WorkerTransportCodec.maximumStageBytes - Int64(total) else {
                    throw OperationError(code: .resourceLimit)
                }
                total += size
                digest = SHA256.hash(data: data as Data)
            }
            return RetainedPage(geometry: geometry, rotation: page.rotationAngle,
                authoredBoxes: authoredBoxes, authoredRotation: keys.contains("Rotate") ? rotation : nil, contents: digest)
        }
    }

    private static func isType(_ dictionary: CGPDFDictionaryRef, _ expected: String) -> Bool {
        var type: UnsafePointer<CChar>?
        return CGPDFDictionaryGetName(dictionary, "Type", &type) && type.map { String(cString: $0) } == expected
    }

    private static func identifiers(_ document: CGPDFDocument) throws -> [Data]? {
        guard let identifier = document.fileIdentifier else { return nil }
        guard CGPDFArrayGetCount(identifier) == 2 else { throw OperationError(code: .unsupportedContent) }
        return try (0..<2).map { index in
            var string: CGPDFStringRef?
            guard CGPDFArrayGetString(identifier, index, &string), let string,
                  (1...1024).contains(CGPDFStringGetLength(string)),
                  let bytes = CGPDFStringGetBytePtr(string) else { throw OperationError(code: .unsupportedContent) }
            return Data(bytes: bytes, count: CGPDFStringGetLength(string))
        }
    }
}