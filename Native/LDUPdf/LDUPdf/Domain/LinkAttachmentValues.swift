import Foundation
import CryptoKit

/// Operation-local bytes from an explicitly selected resource. No path, URL,
/// bookmark, filename lookup or execution authority is represented here.
nonisolated struct SelectedAttachmentResource: Codable, Sendable, Equatable {
    let descriptor: AttachmentDescriptor
    let bytes: Data

    init(descriptor: AttachmentDescriptor, bytes: Data) throws(OperationError) {
        guard bytes.count <= AttachmentDescriptor.maximumDeclaredBytes else { throw OperationError(code: .resourceLimit) }
        guard Int64(bytes.count) == descriptor.declaredBytes, !bytes.isEmpty else {
            throw OperationError(code: .unsupportedContent)
        }
        // Reject invisible direction overrides/isolation controls in display
        // filenames in addition to T032's separator/control/traversal admission.
        guard !descriptor.fileName.unicodeScalars.contains(where: {
            (0x202A...0x202E).contains($0.value) || (0x2066...0x2069).contains($0.value)
        }) else { throw OperationError(code: .unsupportedContent) }
        self.descriptor = descriptor; self.bytes = bytes
    }

    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["descriptor", "bytes"])
        try WorkerTransportCodec.refuseNulls(c)
        try self.init(descriptor: c.value(AttachmentDescriptor.self, "descriptor"), bytes: c.value(Data.self, "bytes"))
    }
}

/// Parent calls this from the new closed content-phase request branch. It is
/// admission only; live annotation membership/fingerprints remain worker work.
nonisolated enum LinkAttachmentWireAdmission {
    // Base64 + the bounded manifest/command must fit the EXISTING 1 MiB wire
    // ceiling. Do not raise transport limits to match the 16 MiB metadata cap.
    static let maximumInlineResourceBytes = 512 * 1024

    static func context(sourceHash: String, operation: OperationRequest, manifest: PageManifest) -> SelectionContext {
        SelectionContext(sessionID: operation.sessionID, revisionID: operation.expectedRevisionID,
            pages: manifest.pageIDs.map { id in
                let bytes = Data((sourceHash + ":" + operation.sessionID.rawValue.uuidString + ":"
                    + operation.expectedRevisionID.rawValue.uuidString + ":" + id.rawValue.uuidString).utf8)
                return PageContentIdentity(pageID: id,
                    contentFingerprint: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
            })
    }

    static func validateInspection(_ elements: [ContentElement], sourceHash: String,
                                   operation: OperationRequest, manifest: PageManifest) throws(OperationError) {
        try FoundationValueAdmission.hash(sourceHash)
        try validate(operation: operation, manifest: manifest, resources: [], mutation: false)
        guard elements.count <= 4096, case .content(.hitTest(let pageID, _)) = operation.command,
              let pageIndex = manifest.pageIDs.firstIndex(of: pageID) else { throw OperationError(code: .resourceLimit) }
        let live = context(sourceHash: sourceHash, operation: operation, manifest: manifest)
        var locators = Set<String>()
        for element in elements {
            let locator = element.token.engineObjectLocator
            let parts = locator.split(separator: ":", omittingEmptySubsequences: false)
            guard element.kind == .link || element.kind == .attachment, element.token.pageID == pageID,
                  element.transform == .identity, element.token.boundingQuads == [element.bounds],
                  locators.insert(locator).inserted, parts.count == 4,
                  parts[0] == "t035", parts[1] == "annotation", parts[2] == String(pageIndex),
                  let index = Int(parts[3]), (0..<1000).contains(index), parts[3] == String(index) else {
                throw OperationError(code: .verificationFailed)
            }
            try element.validate(in: live)
        }
    }

    static func validate(operation: OperationRequest, manifest: PageManifest,
                         resources: [SelectedAttachmentResource], mutation: Bool) throws(OperationError) {
        try operation.validate(); _ = try manifest.validated()
        guard !manifest.pageIDs.isEmpty, manifest.pageIDs.count <= 1000,
              (operation.additionalSources ?? []).isEmpty, operation.consentReceipt == nil,
              case .content(let command) = operation.command else { throw OperationError(code: .unsupportedContent) }
        guard resources.count <= 1, resources.allSatisfy({ $0.bytes.count <= maximumInlineResourceBytes }) else {
            throw OperationError(code: .resourceLimit)
        }
        func page(_ pageID: PageID) throws(OperationError) {
            guard manifest.pageIDs.contains(pageID) else { throw OperationError(code: .revisionConflict) }
        }
        func selected(_ token: SelectionToken) throws(OperationError) {
            _ = try ContentSelector(token: token)
            guard token.sessionID == operation.sessionID, token.revisionID == operation.expectedRevisionID else {
                throw OperationError(code: .revisionConflict)
            }
            try page(token.pageID)
        }
        func link(_ target: LinkTargetValue) throws(OperationError) {
            _ = try LinkContentDescriptor(target: target)
            if case .internal(let anchor) = target { try page(anchor.pageID) }
        }
        if !mutation {
            guard case .hitTest(let pageID, _) = command, resources.isEmpty, operation.outputIntent == nil else {
                throw OperationError(code: .unsupportedContent)
            }
            try page(pageID); return
        }
        switch command {
        case .addLink(let pageID, _, let target): try page(pageID); try link(target)
        case .changeLink(let token, let target): try selected(token); try link(target)
        case .removeElement(let token): try selected(token)
        case .addAttachment(let pageID, let name, let id):
            try page(pageID)
            guard resources.count == 1, let resource = resources.first,
                  resource.descriptor.resourceID == id, resource.descriptor.fileName == name else {
                throw OperationError(code: .revisionConflict)
            }
            _ = try SelectedAttachmentResource(descriptor: resource.descriptor, bytes: resource.bytes)
            return
        default: throw OperationError(code: .unsupportedContent)
        }
        guard resources.isEmpty else { throw OperationError(code: .unsupportedContent) }
    }
}
