#if DEBUG
import CoreGraphics
import Foundation
import PDFKit

/// Qualification only, not a second editor or a production command. Called by
/// FoundationStageService on its existing native lane after descriptor admission.
/// Every existing T015 no-edit comparator and normal roundTrip stays unchanged.
nonisolated enum ContentEditProbeStage {
    static func run(_ bytes: Data, request: FoundationStageRequest, credential: EphemeralPDFCredential?,
                    mode: FoundationQualificationMode, safePoint: () throws -> Void,
                    diagnostic: (String, String) -> Void) throws -> (Data, FoundationStageInspection) {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        try safePoint()
        let inspection = try PDFEngine.inspect(bytes, request: request, credential: credential)
        try PermissionAuthorizer.authorize(.edit, request: request.transport.operation, source: request.transport.sources[0],
            inspection: inspection.policy, consent: request.consent?.ephemeral)
        guard request.phase == .roundTrip, request.regenerationIndices == [0], inspection.pageCount == 2,
              !inspection.permissions.encrypted, inspection.signatureCount == 0 else {
            throw OperationError(code: .unsupportedContent)
        }
        if mode.rawValue == "editSubset" {
            try requireMissingSubsetGlyph(bytes)
            // Needed U+005A has no encoding/CharProc in the selected font.
            // No substitution is committed without a separate reviewed choice.
            diagnostic("input", "edit-subset-review")
            throw OperationError(code: .fidelityRequiresReview)
        }
        let before = try PDFKitStage.inventory(bytes, credential: nil)
        let structure = try LDUPdfNativeStage.preservation(bytes, password: nil)
        let facts = try LDUPdfNativeStage.inspect(bytes, password: nil)
        try safePoint()
        let output: Data
        do {
            output = try LDUPdfNativeStage.editProbe(bytes, expectedFacts: facts, mode: mode.rawValue)
        } catch {
            diagnostic("pdfium", "native-rewrite-error")
            switch (error as NSError).code {
            case 2: throw OperationError(code: .resourceLimit)
            case 9: throw OperationError(code: .fidelityRequiresReview)
            case 10:
                diagnostic("pdfium", "edit-stale-rejected")
                throw OperationError(code: .revisionConflict)
            case 5: throw OperationError(code: .unsupportedContent)
            default: throw OperationError(code: .verificationFailed)
            }
        }
        try safePoint()
        guard !output.isEmpty, output.count <= request.transport.stage.byteLimit else { throw OperationError(code: .resourceLimit) }
        let after = try PDFKitStage.inventory(output, credential: nil)
        let savedStructure = try LDUPdfNativeStage.preservation(output, password: nil)
        do { try requireUntouchedResources(structure, savedStructure) }
        catch let error as OperationError {
            if error.code == .fidelityRequiresReview {
                diagnostic("pdfium", "edit-untouched-loss")
                diagnoseUntouchedDifference(structure, savedStructure, diagnostic: diagnostic)
            }
            throw error
        }
        guard before.attributes == after.attributes, before.encrypted == after.encrypted,
              before.role == after.role, before.access == after.access,
              before.pages.count == 2, after.pages.count == 2,
              before.pages[1] == after.pages[1],
              before.pages[0].media == after.pages[0].media, before.pages[0].crop == after.pages[0].crop,
              before.pages[0].rotation == after.pages[0].rotation else {
            diagnosePlatformDifference(before, after, diagnostic: diagnostic)
            throw OperationError(code: .fidelityRequiresReview)
        }
        let imageEdit = mode.rawValue == "editImage"
        if imageEdit {
            guard before.pages[0].text == after.pages[0].text else { throw OperationError(code: .verificationFailed) }
        } else {
            guard let text = after.pages[0].text, text.contains("NEW_T016"), !text.contains("OLD_T016"),
                  text.contains("KEEP_P1") else { throw OperationError(code: .verificationFailed) }
        }
        // Native full-save output is the qualification artifact. No PDFKit write
        // is needed for this PDFium feasibility gate; native host tests independently
        // check edited placement/pixels and exact untouched image data after readback.
        try safePoint()
        return (output, inspection)
    }


    /// Observation AFTER strict refusal. Only fixed, already-whitelisted labels
    /// leave this function; PDF-supplied resource names/values never do. The two
    /// detail slots plus the root slot fit the existing four-entry sideband.
    private static func diagnoseUntouchedDifference(_ input: Data, _ output: Data,
        diagnostic: (String, String) -> Void) {
        guard let a = (try? JSONSerialization.jsonObject(with: input)) as? [NSArray],
              let b = (try? JSONSerialization.jsonObject(with: output)) as? [NSArray], a.count == b.count else {
            diagnostic("pdfium", "structure-root-count"); return
        }
        for (left, right) in zip(a, b) {
            guard left.count >= 2, left.count == right.count, let kind = left[0] as? String,
                  kind == right[0] as? String else { diagnostic("pdfium", "structure-root-kind"); return }
            if left.isEqual(right) { continue }
            if kind == "Resources", left.count == 3, left[1] as? NSNumber == right[1] as? NSNumber {
                let selected = (left[1] as? NSNumber)?.intValue == 1
                guard let old = dictionary(left[2]), let new = dictionary(right[2]) else {
                    diagnostic("pdfium", "structure-invalid"); return
                }
                if selected, let added = Set(new.keys).subtracting(old.keys).subtracting(["Font", "XObject"]).sorted().first {
                    diagnostic("pdfium", resourceField(added))
                    diagnostic("pdfium", "difference-added")
                    diagnostic("pdfium", "structure-resources"); return
                }
                for category in Set(old.keys).union(new.keys).sorted() {
                    let additionsAllowed = selected && (category == "Font" || category == "XObject")
                    if old[category] == nil && additionsAllowed { continue }
                    let field = resourceField(category)
                    guard let from = old[category], let to = new[category] else {
                        diagnostic("pdfium", field)
                        diagnostic("pdfium", old[category] == nil ? "difference-added" : "difference-removed")
                        diagnostic("pdfium", "structure-resources"); return
                    }
                    if from.isEqual(to) { continue }
                    if let entries = dictionary(from), let saved = dictionary(to) {
                        let names = additionsAllowed ? Set(entries.keys) : Set(entries.keys).union(saved.keys)
                        for name in names.sorted() {
                            if let x = entries[name], let y = saved[name], x.isEqual(y) { continue }
                            let namedEntries = ["Font", "XObject", "ExtGState", "ColorSpace", "Pattern", "Shading", "Properties"]
                            var detail = namedEntries.contains(category) ? field + "-entry" : field
                            if category == "Font", let x = entries[name], let y = saved[name],
                               let font = dictionary(x), let rewritten = dictionary(y),
                               let key = Set(font.keys).union(rewritten.keys).sorted().first(where: { key in
                                   guard let p = font[key], let q = rewritten[key] else { return true }
                                   return !p.isEqual(q)
                               }) {
                                let known = ["Type", "Subtype", "BaseFont", "Name", "Encoding", "FirstChar", "LastChar",
                                    "Widths", "FontDescriptor", "DescendantFonts", "ToUnicode", "CIDSystemInfo", "CIDToGIDMap",
                                    "DW", "W", "DW2", "W2", "FontMatrix", "FontBBox", "CharProcs", "Resources"]
                                detail = known.contains(key) ? "resource-Font-" + key : "resource-Font-unknown-key"
                                diagnostic("pdfium", detail)
                                diagnostic("pdfium", differenceKind(font[key], rewritten[key]))
                            } else {
                                diagnostic("pdfium", detail)
                                diagnostic("pdfium", differenceKind(entries[name], saved[name]))
                            }
                            diagnostic("pdfium", "structure-resources"); return
                        }
                        if additionsAllowed { continue }
                    }
                    diagnostic("pdfium", field)
                    diagnostic("pdfium", differenceKind(from, to))
                    diagnostic("pdfium", "structure-resources"); return
                }
                continue // Only permitted selected-page additions were observed.
            }
            switch kind {
            case "Info": diagnostic("pdfium", "structure-metadata")
            case "Annots": diagnostic("pdfium", "structure-annotations")
            case "AcroForm": diagnostic("pdfium", "structure-forms")
            default: diagnostic("pdfium", "structure-catalog")
            }
            return
        }
        diagnostic("pdfium", "structure-unknown")
    }

    private static func resourceField(_ category: String) -> String {
        switch category {
        case "Font", "XObject", "ExtGState", "ColorSpace", "Pattern", "Shading", "Properties", "ProcSet":
            return "resource-" + category
        default: return "resource-unknown-key"
        }
    }

    private static func differenceKind(_ before: NSArray?, _ after: NSArray?) -> String {
        guard let before else { return "difference-added" }
        guard let after else { return "difference-removed" }
        guard let tag = before.firstObject as? String, tag == after.firstObject as? String else { return "difference-type" }
        if tag == "stream", before.count == 4, after.count == 4 {
            if let a = before[1] as? NSArray, !a.isEqual(after[1]) { return "difference-stream-dictionary" }
            if let a = before[2] as? NSNumber, !a.isEqual(after[2]) { return "difference-stream-format" }
            return "difference-stream-bytes"
        }
        if let a = dictionary(before), let b = dictionary(after), Set(a.keys) != Set(b.keys) {
            return "difference-dictionary-keys"
        }
        return "difference-value"
    }

    private static func diagnosePlatformDifference(_ before: PDFKitStage.Inventory, _ after: PDFKitStage.Inventory,
        diagnostic: (String, String) -> Void) {
        let category: String
        if before.attributes != after.attributes { category = "platform-metadata" }
        else if before.encrypted != after.encrypted || before.role != after.role || before.access != after.access {
            category = "platform-protection"
        } else if before.pages.count != 2 || after.pages.count != 2 { category = "platform-page-count" }
        else if zip(before.pages, after.pages).contains(where: { a, b in
            a.media != b.media || a.crop != b.crop || a.rotation != b.rotation
        }) { category = "platform-geometry" }
        else if before.pages[1].text != after.pages[1].text { category = "platform-text" }
        else if before.pages[1].pixels != after.pages[1].pixels { category = "platform-render" }
        else { category = "platform-unknown" }
        diagnostic("pdfium", category)
    }

    /// Exact mutation delta, NOT a normalization. All existing named resources
    /// must remain byte/value identical; the selected page may only ADD Font or
    /// XObject entries. Catalog/info/annotations and page 2 resources stay exact.
    /// The existing LDUPdfNativeStage.preservation inventory supplies every byte.
    private static func requireUntouchedResources(_ input: Data, _ output: Data) throws {
        guard let a = try JSONSerialization.jsonObject(with: input) as? [NSArray],
              let b = try JSONSerialization.jsonObject(with: output) as? [NSArray], a.count == b.count else {
            throw OperationError(code: .verificationFailed)
        }
        for (left, right) in zip(a, b) {
            guard left.count >= 2, right.count == left.count,
                  left[0] as? String == right[0] as? String else { throw OperationError(code: .verificationFailed) }
            if left[0] as? String == "Resources", left.count == 3, (left[1] as? NSNumber)?.intValue == 1 {
                guard (right[1] as? NSNumber)?.intValue == 1,
                      let old = dictionary(left[2]), let new = dictionary(right[2]),
                      Set(new.keys).subtracting(old.keys).isSubset(of: ["Font", "XObject"]) else {
                    throw OperationError(code: .fidelityRequiresReview)
                }
                for (category, value) in old {
                    guard let rewritten = new[category] else { throw OperationError(code: .fidelityRequiresReview) }
                    if category == "Font" || category == "XObject" {
                        guard let entries = dictionary(value), let saved = dictionary(rewritten),
                              entries.allSatisfy({ key, item in saved[key].map { item.isEqual($0) } == true }) else {
                            throw OperationError(code: .fidelityRequiresReview)
                        }
                    } else if !value.isEqual(rewritten) { throw OperationError(code: .fidelityRequiresReview) }
                }
            } else if !left.isEqual(right) { throw OperationError(code: .fidelityRequiresReview) }
        }
    }
    private static func dictionary(_ value: Any) -> [String: NSArray]? {
        guard let tagged = value as? NSArray, tagged.count == 2, tagged[0] as? String == "dictionary",
              let entries = tagged[1] as? [NSArray] else { return nil }
        var result: [String: NSArray] = [:]
        for entry in entries {
            guard entry.count == 2, let key = entry[0] as? String, let item = entry[1] as? NSArray,
                  result.updateValue(item, forKey: key) == nil else { return nil }
        }
        return result
    }

    /// Synthetic Type3 subset has an actual single encoded A glyph. Check the
    /// font dictionary, declared encoding and CharProcs, not its name alone.
    private static func requireMissingSubsetGlyph(_ bytes: Data) throws {
        guard let provider = CGDataProvider(data: bytes as CFData), let doc = CGPDFDocument(provider),
              let page = doc.page(at: 1), let pageDictionary = page.dictionary else {
            throw OperationError(code: .invalidPDF)
        }
        var resources: CGPDFDictionaryRef?, fonts: CGPDFDictionaryRef?, font: CGPDFDictionaryRef?
        var encoding: CGPDFDictionaryRef?, glyphs: CGPDFDictionaryRef?, differences: CGPDFArrayRef?
        var base: UnsafePointer<CChar>?, subtype: UnsafePointer<CChar>?, glyphName: UnsafePointer<CChar>?
        var first: CGPDFInteger = 0, last: CGPDFInteger = 0, start: CGPDFInteger = 0
        var a: CGPDFStreamRef?, z: CGPDFStreamRef?
        guard CGPDFDictionaryGetDictionary(pageDictionary, "Resources", &resources), let resources,
              CGPDFDictionaryGetDictionary(resources, "Font", &fonts), let fonts,
              CGPDFDictionaryGetDictionary(fonts, "F1", &font), let font,
              CGPDFDictionaryGetName(font, "BaseFont", &base), let base, String(cString: base) == "ABCDEF+T016Subset",
              CGPDFDictionaryGetName(font, "Subtype", &subtype), let subtype, String(cString: subtype) == "Type3",
              CGPDFDictionaryGetInteger(font, "FirstChar", &first), first == 65,
              CGPDFDictionaryGetInteger(font, "LastChar", &last), last == 65,
              CGPDFDictionaryGetDictionary(font, "Encoding", &encoding), let encoding,
              CGPDFDictionaryGetArray(encoding, "Differences", &differences), let differences,
              CGPDFArrayGetCount(differences) == 2, CGPDFArrayGetInteger(differences, 0, &start), start == 65,
              CGPDFArrayGetName(differences, 1, &glyphName), let glyphName, String(cString: glyphName) == "A",
              CGPDFDictionaryGetDictionary(font, "CharProcs", &glyphs), let glyphs,
              CGPDFDictionaryGetCount(glyphs) == 1, CGPDFDictionaryGetStream(glyphs, "A", &a), a != nil,
              !CGPDFDictionaryGetStream(glyphs, "Z", &z) else { throw OperationError(code: .unsupportedContent) }
    }
}
#endif
