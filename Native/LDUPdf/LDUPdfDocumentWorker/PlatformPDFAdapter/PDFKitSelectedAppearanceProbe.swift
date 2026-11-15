#if DEBUG
import CoreGraphics
import Foundation

/// E2 structural-AP candidate, not a qualified Forms/Flatten product command.
/// Selection and consent stay in the existing interface. The worker's native
/// memory adapter detaches only selected graph entries and reuses original APs.
/// No PDFKit redraw or serialization is used to construct these intermediates.
nonisolated enum PDFKitSelectedAppearanceProbe {
    enum Failure: Error, Sendable, Equatable {
        case lossAcknowledgementRequired, unsupportedContent, permissionDenied, resourceLimit, verificationFailed
    }
    struct Selection: Sendable {
        let pageIndex: Int
        let annotationNames: [String]
        let acknowledgedLossOfEditability: Bool
    }
    struct Composition: Sendable {
        let basePDF: Data
        let overlayPDF: Data
        let pageIndex: Int
        let removedFieldNames: Set<String>
        let candidatePDF: Data
        let selectedAnnotationIDs: [String]
        let selectionRootData: Data
    }

    static func flatten(_ bytes: Data, selection: Selection,
                        compose: (Composition) throws -> Data) throws -> Data {
        let composition = try prepare(bytes, selection: selection)
        try requireRemoved(composition.basePDF, selection: selection, fieldNames: composition.removedFieldNames)
        try requireRemoved(composition.candidatePDF, selection: selection, fieldNames: composition.removedFieldNames)
        return try compose(composition)
    }

    /// Public helper interface retained for baseline RED tests. Native SDK calls
    /// run on the existing dedicated lane and under the existing Process mutex.
    /// All three products are private, unverified bytes; no publication authority.
    static func prepare(_ bytes: Data, selection: Selection) throws -> Composition {
        guard selection.acknowledgedLossOfEditability else { throw Failure.lossAcknowledgementRequired }
        guard !bytes.isEmpty, bytes.count <= 16 * 1024 * 1024,
              selection.annotationNames.count <= 64 else { throw Failure.resourceLimit }
        guard selection.pageIndex >= 0, !selection.annotationNames.isEmpty,
              selection.annotationNames.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 256 && !$0.contains("\0") }),
              Set(selection.annotationNames).count == selection.annotationNames.count else {
            throw Failure.unsupportedContent
        }
        do {
            let result = try StructuralPDFAdapter.prepare(bytes, pageIndex: selection.pageIndex,
                annotationIDs: selection.annotationNames)
            return Composition(basePDF: result.basePDF, overlayPDF: result.overlayPDF, pageIndex: selection.pageIndex,
                removedFieldNames: result.removedFieldNames, candidatePDF: result.candidatePDF,
                selectedAnnotationIDs: selection.annotationNames, selectionRootData: bytes)
        } catch let error as Failure { throw error }
        catch {
            let error = error as NSError
            guard error.domain == "LDUPdf.Stage" else { throw Failure.verificationFailed }
            switch error.code {
            case 2: throw Failure.resourceLimit
            case 5: throw Failure.unsupportedContent
            case 8: throw Failure.permissionDenied
            default: throw Failure.verificationFailed
            }
        }
    }

    /// The structural adapter must also detach any selected terminal field
    /// from AcroForm.Fields. A remaining field is a refusal, never a successful
    /// flatten with a hidden/dangling interactive object.
    private static func requireRemoved(_ bytes: Data, selection: Selection, fieldNames: Set<String>) throws {
        guard let provider = CGDataProvider(data: bytes as CFData), let document = CGPDFDocument(provider),
              let catalog = document.catalog, let page = document.page(at: selection.pageIndex + 1)?.dictionary else {
            throw Failure.verificationFailed
        }
        func children(_ parent: CGPDFDictionaryRef, _ key: String) throws -> [CGPDFDictionaryRef] {
            var array: CGPDFArrayRef?
            guard key.withCString({ CGPDFDictionaryGetArray(parent, $0, &array) }), let array else {
                if hasKey(parent, key) { throw Failure.unsupportedContent }
                return []
            }
            let count = CGPDFArrayGetCount(array)
            guard count <= 1_000 else { throw Failure.resourceLimit }
            return try (0..<count).map { offset in
                var child: CGPDFDictionaryRef?
                guard CGPDFArrayGetDictionary(array, offset, &child), let child else { throw Failure.unsupportedContent }
                return child
            }
        }
        func text(_ dictionary: CGPDFDictionaryRef, _ key: String) -> String? {
            var string: CGPDFStringRef?
            guard key.withCString({ CGPDFDictionaryGetString(dictionary, $0, &string) }), let string,
                  let value = CGPDFStringCopyTextString(string) else { return nil }
            return value as String
        }
        let names = Set(selection.annotationNames)
        guard try children(page, "Annots").allSatisfy({ text($0, "NM").map { !names.contains($0) } ?? true }) else {
            throw Failure.verificationFailed
        }
        var form: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(catalog, "AcroForm", &form), let form else {
            if hasKey(catalog, "AcroForm") { throw Failure.unsupportedContent }
            return
        }
        var remaining = try children(form, "Fields"), seen: [CGPDFDictionaryRef] = []
        while let field = remaining.popLast() {
            guard seen.count < 1_000, !seen.contains(field) else { throw Failure.unsupportedContent }
            seen.append(field)
            guard text(field, "NM").map({ !names.contains($0) }) ?? true,
                  text(field, "T").map({ !fieldNames.contains($0) }) ?? true else { throw Failure.verificationFailed }
            remaining += try children(field, "Kids")
        }
    }

    private static func hasKey(_ dictionary: CGPDFDictionaryRef, _ key: String) -> Bool {
        var object: CGPDFObjectRef?
        return key.withCString { CGPDFDictionaryGetObject(dictionary, $0, &object) }
    }
}
#endif
