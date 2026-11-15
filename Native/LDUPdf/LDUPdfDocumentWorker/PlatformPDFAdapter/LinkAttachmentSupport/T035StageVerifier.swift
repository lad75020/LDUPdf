import CoreGraphics
import Foundation
#if T035_TEST_HOST
@testable import LDUPdf
#endif

/// Exact request + actual ORIGINAL and candidate bytes are the only evidence.
/// No producer list, metadata receipt, generated UUID or success flag is trusted.
/// This proof is also compiled into the native test target for paired controls.
nonisolated enum T035StageVerifier {
    static func verify(source: Data, candidate: Data, operation: OperationRequest, manifest: PageManifest,
                       resources: [SelectedAttachmentResource] = [],
                       safePoint: @escaping () throws -> Void = {}) throws {
        try operation.validate()
        guard case .content(let command) = operation.command else { throw OperationError(code: .unsupportedContent) }
        let original = try T035AnnotationInventory(bytes: source, manifest: manifest, operation: operation, safePoint: safePoint)
        let actual: T035AnnotationInventory
        do { actual = try T035AnnotationInventory(bytes: candidate, manifest: manifest, operation: operation, safePoint: safePoint) }
        catch let error as OperationError where error.code == .cancelled || error.code == .resourceLimit { throw error }
        catch { throw loss() }
        try verify(original: original, actual: actual, command: command, manifest: manifest, resources: resources, safePoint: safePoint)
    }

    static func verify(original: T035AnnotationInventory, actual: T035AnnotationInventory, command: EditingCommand,
                       manifest: PageManifest, resources: [SelectedAttachmentResource] = [], safePoint: @escaping () throws -> Void) throws {
        let pageIndex: Int, annotationIndex: Int, change: T035Conservation.Change
        let expected: LinkContentDescriptor?, bounds: PDFQuad?
        var attachment: SelectedAttachmentResource?
        switch command {
        case .addLink(let pageID, let geometry, let target):
            guard let ordinal = manifest.pageIDs.firstIndex(of: pageID) else { throw OperationError(code: .revisionConflict) }
            pageIndex = ordinal; annotationIndex = try original.syntax.annotations(page: original.pageReferences[ordinal]).count
            change = .add; bounds = geometry
            expected = try T035AnnotationInventory.validatedTarget(target, context: original.context)
        case .changeLink(let token, let target):
            let selected = try original.bind(token)
            guard selected.element.kind == .link else { throw OperationError(code: .unsupportedContent) }
            pageIndex = selected.pageIndex; annotationIndex = selected.annotationIndex; change = .change; bounds = selected.element.bounds
            expected = try T035AnnotationInventory.validatedTarget(target, context: original.context)
        case .removeElement(let token):
            let selected = try original.bind(token)
            pageIndex = selected.pageIndex; annotationIndex = selected.annotationIndex; change = .remove; bounds = nil; expected = nil
        case .addAttachment(let pageID, let fileName, let resourceID):
            guard let ordinal = manifest.pageIDs.firstIndex(of: pageID), resources.count == 1, let resource = resources.first,
                  resource.descriptor.resourceID == resourceID, resource.descriptor.fileName == fileName,
                  let page = original.document.page(at: ordinal+1) else { throw OperationError(code: .revisionConflict) }
            _ = try SelectedAttachmentResource(descriptor: resource.descriptor, bytes: resource.bytes)
            pageIndex = ordinal; annotationIndex = try original.syntax.annotations(page: original.pageReferences[ordinal]).count
            change = .add; expected = nil; attachment = resource
            let box = page.getBoxRect(.mediaBox).intersection(page.getBoxRect(.cropBox))
            guard !box.isNull, box.width >= 60, box.height >= 120 else { throw OperationError(code: .unsupportedContent) }
            bounds = PDFQuad(lowerLeft: .init(x: box.minX+20,y: box.maxY-100), lowerRight: .init(x: box.minX+40,y: box.maxY-100),
                upperRight: .init(x: box.minX+40,y: box.maxY-80), upperLeft: .init(x: box.minX+20,y: box.maxY-80))
        default: throw OperationError(code: .unsupportedContent)
        }
        do {
            if let attachment {
                guard let selected = actual.entries.first(where: { $0.pageIndex == pageIndex && $0.annotationIndex == annotationIndex }),
                      let saved = selected.attachmentResource, selected.visible, selected.element.editability.editable,
                      selected.element.bounds == bounds, saved.bytes == attachment.bytes,
                      saved.descriptor.fileName == attachment.descriptor.fileName,
                      saved.descriptor.declaredBytes == attachment.descriptor.declaredBytes else { throw loss() }
                let raw = try actual.syntax.dictionary(.reference(selected.reference))
                guard Set(raw.keys).isSubset(of: Set(["Type","Subtype","Rect","FS","F"].map { Data($0.utf8) })) else { throw loss() }
            }
            if let expected {
                guard let bounds, let selected = actual.entries.first(where: { $0.pageIndex == pageIndex && $0.annotationIndex == annotationIndex }),
                      selected.element.payload == .link(descriptor: expected), selected.element.bounds == bounds else { throw loss() }
                if change == .add {
                    guard selected.visible, selected.element.editability.editable else { throw loss() }
                    let raw = try actual.syntax.dictionary(.reference(selected.reference))
                    let allowed = Set(["Type", "Subtype", "Rect", "Border", "BS", "C", "F", "P", "A", "Dest", "H"].map { Data($0.utf8) })
                    guard Set(raw.keys).isSubset(of: allowed) else { throw loss() }
                }
            }
            try T035Conservation.verify(before: original.syntax, after: actual.syntax,
                original: original.document, candidate: actual.document, pageIndex: pageIndex,
                annotationIndex: annotationIndex, operation: change, safePoint: safePoint)
            try safePoint()
        } catch let error as OperationError where error.code == .cancelled || error.code == .resourceLimit { throw error }
        catch { throw loss() }
    }
    private static func loss() -> OperationError { OperationError(code: .fidelityRequiresReview) }
}
