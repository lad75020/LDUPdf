import CryptoKit
import Foundation
import PDFKit
#if T035_TEST_HOST
@testable import LDUPdf
#endif

nonisolated enum FormService {
    static func inventory(_ bytes: Data, revision: RevisionBinding, manifest: PageManifest,
                          safePoint: @escaping () throws -> Void) throws -> FormInventory {
        let input = try File(bytes, revision: revision, manifest: manifest, safePoint: safePoint)
        let document = try input.readBack(bytes, changedText: nil)
        let fields = input.fields.map(\.value)
        #if T035_TEST_HOST
        _ = document
        return try FormInventory(fields: fields)
        #else
        let catalog: FormFlattenAnnotationCatalog
        do {
            catalog = try input.flattenAnnotations(document)
        } catch let error as OperationError where error.code == .unsupportedContent {
            catalog = try .init(choices: [], isComplete: false)
        }
        let limit = WorkerTransportCodec.maximumWireBytes - 4096
        let inventory = try FormInventory(fields: fields, flattenAnnotations: catalog)
        if try JSONEncoder().encode(inventory).count <= limit { return inventory }
        let fieldsOnly = try FormInventory(fields: fields)
        guard try JSONEncoder().encode(fieldsOnly).count <= limit else {
            throw OperationError(code: .resourceLimit)
        }
        var lower = 0, upper = catalog.choices.count
        while lower < upper {
            try safePoint()
            let count = lower + (upper - lower + 1) / 2
            let partial = try FormFlattenAnnotationCatalog(choices: Array(catalog.choices.prefix(count)), isComplete: false)
            let reply = try FormInventory(fields: fields, flattenAnnotations: partial)
            if try JSONEncoder().encode(reply).count <= limit { lower = count }
            else { upper = count - 1 }
        }
        guard lower > 0 else { return fieldsOnly }
        return try FormInventory(fields: fields, flattenAnnotations: .init(
            choices: Array(catalog.choices.prefix(lower)), isComplete: false))
        #endif
    }

    static func setValue(_ change: FormValueChange, in bytes: Data, revision: RevisionBinding, manifest: PageManifest,
                         byteLimit: Int64, safePoint: @escaping () throws -> Void) throws -> Data {
        let input = try File(bytes, revision: revision, manifest: manifest, safePoint: safePoint)
        guard let field = input.fields.first(where: { $0.value.fullyQualifiedName == change.field }) else { throw refused }
        guard !field.value.flags.readOnly else { throw OperationError(code: .permissionDenied) }
        guard field.value.type != .signature, !input.needsAppearances else { throw refused }
        let expected = try input.normalized(change.value, field: field)
        var editor = Editor()
        try input.update(field, value: expected, using: &editor)
        let bytes = try input.write(editor.values, added: editor.added, byteLimit: byteLimit)
        do {
            let reopened = try File(bytes, revision: revision, manifest: manifest, safePoint: safePoint)
            try input.verify(reopened, edits: editor, selected: field, expected: expected)
            try reopened.readBack(bytes, changedText: field.value.type == .text ? field.reference : nil)
        } catch let error as OperationError where error.code == .cancelled || error.code == .resourceLimit {
            throw error
        } catch {
            throw OperationError(code: .verificationFailed)
        }
        try safePoint()
        return bytes
    }

    static func requireCertificateSigningEligibility(for operation: OperationRequest, source: WorkerSourceDescriptor,
                                                     in bytes: Data, manifest: PageManifest,
                                                     safePoint: @escaping () throws -> Void) throws {
        _ = try certificateSigningInput(for: operation, source: source, in: bytes, manifest: manifest, safePoint: safePoint)
    }

    static func makeCertificateSigningCandidate(for operation: OperationRequest, source: WorkerSourceDescriptor,
                                                in bytes: Data, manifest: PageManifest, byteLimit: Int64,
                                                safePoint: @escaping () throws -> Void,
                                                signDetachedCMS: (Data) throws -> Data) throws -> Data {
        let (input, selected) = try certificateSigningInput(for: operation, source: source, in: bytes,
            manifest: manifest, safePoint: safePoint)
        return try input.signingCandidate(for: selected, byteLimit: min(byteLimit, WorkerTransportCodec.maximumStageBytes),
            signDetachedCMS: signDetachedCMS)
    }

    private static func certificateSigningInput(for operation: OperationRequest, source: WorkerSourceDescriptor,
                                                 in bytes: Data, manifest: PageManifest,
                                                 safePoint: @escaping () throws -> Void) throws -> (File, Field) {
        try safePoint()
        try operation.validate()
        guard case .forms(.prepareCertificateSigning(let selection)) = operation.command else { throw refused }
        guard source.operationID == operation.operationID, source.sessionID == operation.sessionID,
              source.revision.revisionID == operation.expectedRevisionID else {
            throw OperationError(code: .revisionConflict)
        }
        try source.revision.validate()
        guard !bytes.isEmpty, Int64(bytes.count) <= WorkerTransportCodec.maximumInputBytes else {
            throw OperationError(code: .resourceLimit)
        }
        guard source.byteCount == Int64(bytes.count), source.identity.contentHash == source.revision.contentHash,
              SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == source.revision.contentHash else {
            throw OperationError(code: .sourceChanged)
        }
        _ = try manifest.validated()
        let input = try File(bytes.startIndex == 0 ? bytes : Data(bytes), revision: source.revision,
            manifest: manifest, safePoint: safePoint)
        let selected = try input.requireCertificateSigningEligibility(selectedName: selection.field)
        try safePoint()
        return (input, selected)
    }

    private static var refused: OperationError { OperationError(code: .unsupportedContent) }
    private typealias Value = T035PDFValue
    private typealias Reference = T035PDFReference
    private typealias DictionaryValue = [Data: Value]

    private nonisolated struct Widget {
        let reference: Reference
        let dictionary: DictionaryValue
        let page: Int
        let bounds: PDFRect
        let on: String?
        let appearance: FormAppearanceState
    }

    private nonisolated struct Field {
        let reference: Reference
        let dictionary: DictionaryValue
        let widgets: [Widget]
        let value: FormField
        let inherited: DictionaryValue
        let flags: Int
    }

    private nonisolated struct Editor {
        var values: [Reference: DictionaryValue] = [:]
        var added: [Value] = []

        mutating func update(_ reference: Reference, original: DictionaryValue, _ changes: (inout DictionaryValue) -> Void) {
            var dictionary = values[reference] ?? original
            changes(&dictionary)
            values[reference] = dictionary
        }
    }

    private nonisolated final class File {
        let bytes: Data
        let syntax: T035PDFSyntax
        let revision: RevisionBinding
        let manifest: PageManifest
        let safePoint: () throws -> Void
        let entries: [(reference: Reference, offset: Int)]
        let xref: Int
        let pages: [Reference]
        var fields: [Field] = []
        private var visited: Set<Reference> = []
        private var placements: [Reference: Int] = [:]
        private(set) var needsAppearances = false

        init(_ bytes: Data, revision: RevisionBinding, manifest: PageManifest,
             safePoint: @escaping () throws -> Void) throws {
            self.bytes = bytes
            self.revision = revision
            self.manifest = manifest
            self.safePoint = safePoint
            syntax = try T035PDFSyntax(bytes, safePoint: safePoint)
            let layout = try Self.offsets(bytes)
            entries = layout.0
            xref = layout.1
            pages = try syntax.pageReferences()
            guard pages.count == manifest.pageIDs.count else { throw refused }
            for (index, page) in pages.enumerated() {
                try safePoint()
                for annotation in try syntax.annotations(page: page) {
                    let dictionary = try syntax.dictionary(annotation)
                    if try name(dictionary[key("Subtype")]) == "Widget" {
                        guard case .reference(let reference) = annotation,
                              dictionary[key("P")] == nil || dictionary[key("P")] == .reference(page),
                              placements.updateValue(index, forKey: reference) == nil else { throw refused }
                        guard placements.count <= 2048 else { throw OperationError(code: .resourceLimit) }
                    }
                }
            }
            guard let root = syntax.trailer[key("Root")] else { throw refused }
            let catalog = try syntax.dictionary(root)
            try passive(catalog)
            if let formValue = catalog[key("AcroForm")] {
                let form = try syntax.dictionary(formValue)
                try passive(form)
                if let flag = form[key("NeedAppearances")] {
                    guard case .boolean(let value) = try syntax.resolve(flag) else { throw refused }
                    needsAppearances = value
                }
                guard let roots = form[key("Fields")] else { throw refused }
                var defaults: DictionaryValue = [:]
                defaults[key("DA")] = form[key("DA")]
                for node in try syntax.array(roots) { try visit(node, parent: nil, prefix: [], inherited: defaults) }
            }
            guard placements.isEmpty else { throw refused }
            _ = try FormInventory(fields: fields.map(\.value))
        }

        func requireCertificateSigningEligibility(selectedName: String) throws -> Field {
            let signatureFields = fields.filter { $0.value.type == .signature }
            guard !needsAppearances, let selected = signatureFields.first(where: {
                $0.value.fullyQualifiedName.utf8.elementsEqual(selectedName.utf8)
            }) else { throw refused }
            guard !selected.value.flags.readOnly else { throw OperationError(code: .permissionDenied) }

            let catalog = try syntax.dictionary(syntax.root)
            guard try resolved(catalog[key("Perms")]) == .null else { throw signingRestriction }
            if let form = catalog[key("AcroForm")], let flags = try syntax.dictionary(form)[key("SigFlags")] {
                guard let value = try integer(flags), (0...1).contains(value) else { throw signingRestriction }
            }
            for field in signatureFields {
                guard try resolved(field.inherited[key("V")]) == .null else { throw signingRestriction }
                var current: Reference? = field.reference
                while let reference = current {
                    let dictionary = try signingDictionary(reference)
                    guard try resolved(dictionary[key("V")]) == .null,
                          try resolved(dictionary[key("DV")]) == .null else { throw signingRestriction }
                    if field.reference == selected.reference { try requireUnrestrictedSigningNode(dictionary) }
                    if case .reference(let parent)? = dictionary[key("Parent")] { current = parent }
                    else { current = nil }
                }
            }
            for widget in selected.widgets {
                _ = try signingDictionary(pages[widget.page])
                if widget.reference != selected.reference {
                    try requireUnrestrictedSigningNode(signingDictionary(widget.reference))
                }
            }
            try requireUnsignedPassiveObject(syntax.trailer)
            for entry in entries {
                try requireUnsignedPassiveValue(syntax.object(entry.reference))
            }
            for field in fields {
                try safePoint()
                guard case .dictionary = try syntax.object(field.reference),
                      field.dictionary[key("Kids")] == nil, field.dictionary[key("Parent")] == nil,
                      case .string(let name)? = field.dictionary[key("T")],
                      name == key(field.value.fullyQualifiedName), !name.isEmpty,
                      name.allSatisfy({ (32...126).contains($0) && $0 != 46 }) else { throw refused }
            }
            guard selected.dictionary[key("FT")] == pdfName("Sig") else { throw refused }
            return selected
        }

        func signingCandidate(for selected: Field, byteLimit: Int64, signDetachedCMS: (Data) throws -> Data) throws -> Data {
            guard byteLimit > 0, entries.count + 2 <= T035PDFSyntax.maximumObjects else {
                throw OperationError(code: .resourceLimit)
            }

            let reference = Reference(object: entries.count + 1, generation: 0)
            let capacity = 8 * 1024
            let placeholder = Data(repeating: 0, count: capacity)
            let byteRangeKey = key("ByteRange"), contentsKey = key("Contents")
            let emptyRange = Value.array([.number("0")] + Array(repeating: .number("0000000000"), count: 3))
            var signature: DictionaryValue = [key("Type"): pdfName("Sig"), key("Filter"): pdfName("Adobe.PPKLite"),
                key("SubFilter"): pdfName("adbe.pkcs7.detached"), byteRangeKey: emptyRange, contentsKey: .string(placeholder)]
            var edits = Editor(added: [.dictionary(signature)])
            edits.update(selected.reference, original: selected.dictionary) { $0[key("V")] = .reference(reference) }
            var candidate = try write(edits.values, added: edits.added, byteLimit: byteLimit)
            let span = try signingContentsSpan(in: candidate, field: selected.reference, signature: reference)

            let serializedRange = serialize(emptyRange)
            let rangePrefix = key("/ByteRange ")
            let contentsPrefix = key(" /Contents ")
            let rangeEnd = span.lowerBound - contentsPrefix.count
            let rangeStart = rangeEnd - serializedRange.count
            guard rangeStart >= rangePrefix.count, span.upperBound < candidate.count, span.count == capacity * 2 + 2,
                  candidate[(rangeStart - rangePrefix.count)..<rangeStart] == rangePrefix,
                  candidate[rangeStart..<rangeEnd] == serializedRange,
                  candidate[rangeEnd..<span.lowerBound] == contentsPrefix else { throw refused }
            let ranges = [span.lowerBound, span.upperBound, candidate.count - span.upperBound]
            let byteRange = Value.array([.number("0")] + ranges.map { .number(String(format: "%010lld", Int64($0))) })
            let filledRange = serialize(byteRange)
            guard filledRange.count == serializedRange.count else { throw refused }
            candidate.replaceSubrange(rangeStart..<rangeEnd, with: filledRange)

            try safePoint()
            var covered = Data(candidate[..<span.lowerBound])
            covered.append(contentsOf: candidate[span.upperBound...])
            try safePoint()
            var cms = try signDetachedCMS(covered)
            try safePoint()
            guard cms.count <= capacity else { throw OperationError(code: .resourceLimit) }
            guard !cms.isEmpty else { throw OperationError(code: .verificationFailed) }
            cms.append(Data(repeating: 0, count: capacity - cms.count))
            candidate.replaceSubrange((span.lowerBound + 1)..<(span.upperBound - 1), with: key(hex(cms)))
            signature[byteRangeKey] = byteRange
            signature[contentsKey] = .string(cms)
            edits.added = [.dictionary(signature)]

            do {
                try verifyGraph(T035PDFSyntax(candidate, safePoint: safePoint), edits: edits)
                try safePoint()
                let verification = try SavedPDFSignatureVerifier.verify(candidate, fieldName: selected.value.fullyQualifiedName,
                    fieldReference: selected.reference, anchors: [], verificationDate: Date(), safePoint: safePoint)
                try safePoint()
                guard verification.integrity == .valid, verification.trust == .notEvaluated else { throw refused }
            } catch let error as OperationError where error.code == .cancelled || error.code == .resourceLimit {
                throw error
            } catch {
                throw OperationError(code: .verificationFailed)
            }
            return candidate
        }

        private func signingContentsSpan(in bytes: Data, field: Reference, signature: Reference) throws -> Range<Int> {
            let prepared = try T035PDFSyntax(bytes, captureSignatureContents: true, safePoint: safePoint)
            try prepared.requirePassiveSignatureProfile(field: field, signature: signature)
            guard let span = prepared.signatureContentsSpan(for: signature) else { throw refused }
            return span
        }

        private var signingRestriction: OperationError { OperationError(code: .fidelityRequiresReview) }

        private func signingDictionary(_ reference: Reference) throws -> DictionaryValue {
            guard case .dictionary(let dictionary) = try syntax.object(reference) else { throw refused }
            return dictionary
        }

        private func requireUnrestrictedSigningNode(_ dictionary: DictionaryValue) throws {
            guard try resolved(dictionary[key("SV")]) == .null,
                  try resolved(dictionary[key("Lock")]) == .null else { throw signingRestriction }
        }

        private func requireUnsignedPassiveValue(_ value: Value) throws {
            switch value {
            case .dictionary(let dictionary):
                try requireUnsignedPassiveObject(dictionary)
            case .stream(let dictionary, _):
                guard dictionary[key("F")] == nil, dictionary[key("FFilter")] == nil,
                      dictionary[key("FDecodeParms")] == nil else { throw refused }
                try requireUnsignedPassiveObject(dictionary)
            case .array(let items):
                for item in items { try requireUnsignedPassiveValue(item) }
            default: break
            }
        }

        private func requireUnsignedPassiveObject(_ dictionary: DictionaryValue) throws {
            try safePoint()
            let type = try resolved(dictionary[key("Type")])
            let transform = try resolved(dictionary[key("TransformMethod")])
            guard type != pdfName("Sig"), type != pdfName("DocTimeStamp"),
                  transform != pdfName("DocMDP"), transform != pdfName("FieldMDP"),
                  dictionary[key("ByteRange")] == nil else { throw signingRestriction }
            if try resolved(dictionary[key("FT")]) == pdfName("Sig") {
                guard try resolved(dictionary[key("V")]) == .null,
                      try resolved(dictionary[key("DV")]) == .null else { throw signingRestriction }
            }
            guard type != pdfName("Action"), dictionary[key("PresSteps")] == nil,
                  try resolved(dictionary[key("A")]) == .null else { throw refused }
            let subtype = try resolved(dictionary[key("Subtype")])
            guard subtype != pdfName("RichMedia"), subtype != pdfName("Screen"), subtype != pdfName("3D") else { throw refused }
            for value in dictionary.values { try requireUnsignedPassiveValue(value) }
        }

        private func resolved(_ value: Value?) throws -> Value {
            try value.map(syntax.resolve) ?? .null
        }

        #if !T035_TEST_HOST
        func flattenAnnotations(_ document: PDFDocument) throws -> FormFlattenAnnotationCatalog {
            var choices: [FormsAnnotationChoice] = []
            var objects: Set<Reference> = []
            var identities: Set<UUID> = []
            var duplicates: Set<UUID> = []
            var readBackIdentities: Set<UUID> = []
            var complete = true
            for (pageIndex, page) in pages.enumerated() {
                try safePoint()
                let annotations = try syntax.annotations(page: page)
                guard annotations.count <= FormFlattenAnnotationCatalog.maximumAnnotations - objects.count,
                      let readBackPage = document.page(at: pageIndex) else {
                    return try .init(choices: [], isComplete: false)
                }
                let readBack = readBackPage.annotations
                guard readBack.count <= 1000,
                      readBack.count <= FormFlattenAnnotationCatalog.maximumAnnotations - readBackIdentities.count else {
                    return try .init(choices: [], isComplete: false)
                }
                let countsMatch = annotations.count == readBack.count
                if !countsMatch { complete = false }
                for (ordinal, annotation) in readBack.enumerated() {
                    try safePoint()
                    let identity = SelectiveFlattenService.annotationIdentity(annotation, revision, pageIndex, ordinal)
                    guard readBackIdentities.insert(identity).inserted else {
                        return try .init(choices: [], isComplete: false)
                    }
                }
                var media: [Double]?
                var checkedMedia = false
                for (ordinal, annotation) in annotations.enumerated() {
                    try safePoint()
                    let dictionary = try syntax.dictionary(annotation)
                    let owner = try resolved(dictionary[key("P")])
                    guard case .reference(let reference) = annotation, objects.insert(reference).inserted,
                          owner == .null || dictionary[key("P")] == .reference(page) else {
                        return try .init(choices: [], isComplete: false)
                    }
                    let subtype = try resolved(dictionary[key("Subtype")])
                    guard subtype != pdfName("Widget") else { continue }
                    let rawName = try resolved(dictionary[key("NM")])
                    let storedName: String?
                    switch rawName {
                    case .null: storedName = nil
                    case .string(let bytes): storedName = flattenName(bytes)
                    default: return try .init(choices: [], isComplete: false)
                    }
                    let identity = SelectiveFlattenService.annotationIdentity(name: storedName,
                        revisionHash: revision.contentHash, pageIndex: pageIndex, ordinal: ordinal)
                    if !identities.insert(identity).inserted { duplicates.insert(identity) }
                    guard subtype == pdfName("Square") else { continue }
                    if !checkedMedia {
                        media = try flattenMedia(page)
                        checkedMedia = true
                    }
                    guard let media, let rect = try flattenRectangle(dictionary[key("Rect")]),
                          rect[0] >= media[0], rect[1] >= media[1], rect[2] <= media[2], rect[3] <= media[3],
                          try syntax.integer(resolved(dictionary[key("F")])) == 4,
                          try flattenSquareIsStructurallyEligible(dictionary), countsMatch, rawName == .null || storedName != nil else {
                        complete = false
                        continue
                    }
                    let bounds = PDFRect(x: rect[0], y: rect[1], width: rect[2] - rect[0], height: rect[3] - rect[1])
                    guard flattenSquareMatches(readBack[ordinal], bounds: bounds, name: storedName) else {
                        complete = false
                        continue
                    }
                    choices.append(try .init(target: .init(pageID: manifest.pageIDs[pageIndex], annotationID: identity),
                        ordinal: ordinal, bounds: bounds))
                }
            }
            try safePoint()
            return try .init(choices: choices.filter { $0.target.annotationID.map { !duplicates.contains($0) } ?? false },
                             isComplete: complete && duplicates.isEmpty)
        }

        private func flattenSquareMatches(_ annotation: PDFAnnotation, bounds: PDFRect, name: String?) -> Bool {
            guard annotation.type == "Square" || annotation.type == "/Square",
                  annotation.bounds == CGRect(x: bounds.x, y: bounds.y, width: bounds.width, height: bounds.height) else {
                return false
            }
            let observed = annotation.value(forAnnotationKey: .name)
            guard let name else { return observed == nil }
            guard let readBackName = observed as? String else { return false }
            return name.utf8.elementsEqual(readBackName.utf8)
        }

        private func flattenSquareIsStructurallyEligible(_ dictionary: DictionaryValue) throws -> Bool {
            for entry in ["A", "AA", "IRT", "Popup", "OC", "StructParent", "Parent", "FT", "Kids"] {
                guard try resolved(dictionary[key(entry)]) == .null else { return false }
            }
            let type = try resolved(dictionary[key("Type")])
            let blend = try resolved(dictionary[key("BM")])
            guard type == .null || type == pdfName("Annot"), blend == .null || blend == pdfName("Normal") else { return false }
            let opacity = try resolved(dictionary[key("CA")])
            if opacity == .null { return true }
            guard case .number(let token) = opacity else { return false }
            return Double(token) == 1
        }

        private func flattenName(_ bytes: Data) -> String? {
            if bytes.starts(with: [0xfe, 0xff]) || bytes.starts(with: [0xff, 0xfe]) {
                let payload = bytes.dropFirst(2)
                // Foundation can discard a trailing partial UTF-16 code unit.
                guard payload.count.isMultiple(of: 2) else { return nil }
                let encoding: String.Encoding = bytes.first == 0xfe ? .utf16BigEndian : .utf16LittleEndian
                guard let name = String(data: payload, encoding: encoding),
                      let encoded = name.data(using: encoding), encoded.elementsEqual(payload) else { return nil }
                return name
            }
            if bytes.starts(with: [0xef, 0xbb, 0xbf]) { return String(data: bytes.dropFirst(3), encoding: .utf8) }
            return String(data: bytes, encoding: .ascii)
        }

        private func flattenRectangle(_ value: Value?) throws -> [Double]? {
            guard case .array(let coordinates) = try resolved(value), coordinates.count == 4 else { return nil }
            var rect: [Double] = []
            for coordinate in coordinates {
                guard case .number(let token) = try syntax.resolve(coordinate), let number = Double(token),
                      abs(number) <= FormFlattenAnnotationCatalog.maximumCoordinate else { return nil }
                rect.append(number)
            }
            return rect[0] < rect[2] && rect[1] < rect[3] ? rect : nil
        }

        private func flattenMedia(_ page: Reference) throws -> [Double]? {
            let leaf = try syntax.dictionary(.reference(page))
            let unit = try resolved(leaf[key("UserUnit")])
            if unit != .null {
                guard case .number(let token) = unit, Double(token) == 1 else { return nil }
            }
            guard try resolved(leaf[key("Group")]) == .null, try resolved(leaf[key("AA")]) == .null else { return nil }
            var attributes: DictionaryValue = [:]
            var node: Value? = .reference(page)
            let keys = [key("MediaBox"), key("CropBox"), key("Rotate")]
            for _ in 0...32 {
                guard let current = node else { break }
                let dictionary = try syntax.dictionary(current)
                for attribute in keys where attributes[attribute] == nil {
                    let value = try resolved(dictionary[attribute])
                    if value != .null { attributes[attribute] = value }
                }
                if attributes.count == keys.count { break }
                node = dictionary[key("Parent")]
            }
            if let rotation = attributes[key("Rotate")], syntax.integer(rotation) != 0 { return nil }
            guard let media = try flattenRectangle(attributes[key("MediaBox")]), media[0] == 0, media[1] == 0 else { return nil }
            if let crop = attributes[key("CropBox")], try flattenRectangle(crop) != media { return nil }
            return media
        }
        #endif

        private func visit(_ node: Value, parent: Reference?, prefix: [String], inherited: DictionaryValue) throws {
            try safePoint()
            let (reference, dictionary) = try fieldNode(node, parent: parent)
            guard prefix.count < 32, let partial = try text(dictionary[key("T")]), !partial.contains(".") else { throw refused }
            let path = prefix + [partial]
            var attributes = inherited
            for entry in ["FT", "Ff", "V", "DV", "Opt", "DA", "Q", "MaxLen"] {
                if let value = dictionary[key(entry)] { attributes[key(entry)] = value }
            }
            let kids = try dictionary[key("Kids")].map(syntax.array) ?? []
            let merged = try name(dictionary[key("Subtype")]) == "Widget"
            var widgets: [(Reference, DictionaryValue)] = []
            if merged {
                guard kids.isEmpty else { throw refused }
                widgets.append((reference, dictionary))
            } else {
                let kidsAreWidgets = try kids.map { child in
                    let contents = try syntax.dictionary(child)
                    return try name(contents[key("Subtype")]) == "Widget" && contents[key("T")] == nil
                }
                if kidsAreWidgets.contains(false) {
                    guard !kidsAreWidgets.contains(true) else { throw refused }
                    for child in kids { try visit(child, parent: reference, prefix: path, inherited: attributes) }
                    return
                }
                for child in kids {
                    let (widget, content) = try fieldNode(child, parent: reference)
                    guard ["Kids", "FT", "Ff", "V", "DV", "Opt"].allSatisfy({ content[key($0)] == nil }) else { throw refused }
                    widgets.append((widget, content))
                }
            }
            guard !widgets.isEmpty else { throw refused }
            guard widgets.count <= 128, fields.count < 512 else { throw OperationError(code: .resourceLimit) }
            try append(reference, dictionary: dictionary, path: path, attributes: attributes, widgets: widgets)
        }

        private func fieldNode(_ node: Value, parent: Reference?) throws -> (Reference, DictionaryValue) {
            guard case .reference(let reference) = node, visited.insert(reference).inserted else { throw refused }
            let dictionary = try syntax.dictionary(node)
            guard dictionary[key("Parent")] == parent.map(Value.reference) else { throw refused }
            try passive(dictionary)
            return (reference, dictionary)
        }

        private func passive(_ dictionary: DictionaryValue) throws {
            guard ["A", "AA", "XFA", "JS", "JavaScript", "OpenAction"].allSatisfy({ dictionary[key($0)] == nil }) else { throw refused }
        }

        private func append(_ reference: Reference, dictionary: DictionaryValue, path: [String], attributes: DictionaryValue,
                            widgets: [(Reference, DictionaryValue)]) throws {
            let flags = try integer(attributes[key("Ff")]) ?? 0
            guard (0...Int(UInt32.max)).contains(flags) else { throw refused }
            let type: FormFieldType
            var mode: FormChoiceMode?
            switch try name(attributes[key("FT")]) {
            case "Tx": type = .text
            case "Btn":
                guard flags & (1 << 16) == 0, attributes[key("Opt")] == nil else { throw refused }
                type = flags & (1 << 15) == 0 ? .check : .radio
            case "Ch":
                type = .choice
                mode = flags & (1 << 17) != 0 ? .combo : (flags & (1 << 21) != 0 ? .multiSelectList : .singleSelectList)
            case "Sig": type = .signature
            default: throw refused
            }
            let current = try fieldValue(attributes[key("V")], type: type, mode: mode)
            let defaultValue = try fieldValue(attributes[key("DV")], type: type, mode: mode)
            let located = try widgets.map { reference, contents in
                try widget(reference, dictionary: contents, type: type, current: current)
            }
            let options: [FormFieldOption]
            if type == .choice {
                guard let choices = attributes[key("Opt")] else { throw refused }
                options = try self.options(choices)
                if let indices = dictionary[key("I")] {
                    let values = try syntax.array(indices).map { value -> String in
                        guard let index = try integer(value), options.indices.contains(index) else { throw refused }
                        return options[index].id
                    }
                    switch current {
                    case .list(let ids): guard values == ids else { throw refused }
                    case .combo(let id): guard values == [id] else { throw refused }
                    case nil: guard values.isEmpty else { throw refused }
                    default: throw refused
                    }
                }
            } else {
                let onStates = located.compactMap(\.on)
                if type == .check, Set(onStates).count != 1 { throw refused }
                options = try Array(Set(onStates)).sorted().map { try FormFieldOption(id: $0, label: $0) }
            }
            let state = [FormAppearanceState.malformed, .missing, .stale, .stored].first {
                candidate in located.contains { $0.appearance == candidate }
            } ?? .unknown
            let typedWidgets = try located.map { widget in
                try FormWidget(widgetID: id(widget.reference, kind: "widget"), pageID: manifest.pageIDs[widget.page],
                    bounds: widget.bounds, radioOptionID: type == .radio ? widget.on : nil)
            }
            let field = try FormField(fieldID: id(reference, kind: "field"), fullyQualifiedName: path.joined(separator: "."),
                type: type, widgets: typedWidgets, choiceMode: mode,
                flags: .init(required: flags & 2 != 0, readOnly: flags & 1 != 0, multiline: type == .text && flags & (1 << 12) != 0),
                options: options, groupID: type == .radio ? id(reference, kind: "radio") : nil,
                defaultValue: defaultValue, currentValue: current, appearanceState: state)
            fields.append(Field(reference: reference, dictionary: dictionary, widgets: located, value: field,
                inherited: attributes, flags: flags))
        }

        private func widget(_ reference: Reference, dictionary: DictionaryValue, type: FormFieldType,
                            current: FieldValue?) throws -> Widget {
            guard let page = placements.removeValue(forKey: reference), let rect = dictionary[key("Rect")] else { throw refused }
            let bounds = try rectangle(rect)
            var state: FormAppearanceState = .missing
            var on: String?
            if let ap = dictionary[key("AP")] {
                if case .dictionary(let appearances) = try syntax.resolve(ap) {
                    if let normal = appearances[key("N")] {
                        if type == .check || type == .radio {
                            let states = try syntax.dictionary(normal)
                            guard states.count == 2, let off = states[key("Off")],
                                  let active = states.first(where: { $0.key != key("Off") }),
                                  let export = String(data: active.key, encoding: .utf8),
                                  try validAppearance(off), try validAppearance(active.value) else { throw refused }
                            on = export
                            let expected: String
                            switch current {
                            case .checkboxState(let selected), .radio(let selected): expected = selected == export ? export : "Off"
                            default: expected = "Off"
                            }
                            state = try name(dictionary[key("AS")]) == expected ? .stored : .stale
                        } else {
                            state = try validAppearance(normal) ? .stored : .malformed
                        }
                    }
                } else { state = .malformed }
            }
            if (type == .check || type == .radio), on == nil { throw refused }
            if needsAppearances, state == .stored { state = .stale }
            return Widget(reference: reference, dictionary: dictionary, page: page, bounds: bounds, on: on, appearance: state)
        }

        private func validAppearance(_ value: Value) throws -> Bool {
            guard case .stream(let dictionary, let bytes) = try syntax.resolve(value),
                  dictionary[key("Subtype")] == pdfName("Form"), let bounds = dictionary[key("BBox")],
                  (try? rectangle(bounds)) != nil else { return false }
            return !(try syntax.decodedStream(bytes, dictionary: dictionary)).isEmpty
        }

        private func options(_ value: Value) throws -> [FormFieldOption] {
            let options = try syntax.array(value)
            guard options.count <= 128 else { throw OperationError(code: .resourceLimit) }
            return try options.map { option in
                if case .array(let pair) = try syntax.resolve(option) {
                    guard pair.count == 2, let id = try text(pair[0]), let label = try text(pair[1]) else { throw refused }
                    return try FormFieldOption(id: id, label: label)
                }
                guard let id = try text(option) else { throw refused }
                return try FormFieldOption(id: id, label: id)
            }
        }

        private func fieldValue(_ value: Value?, type: FormFieldType, mode: FormChoiceMode?) throws -> FieldValue? {
            guard let value, try syntax.resolve(value) != .null else { return nil }
            switch type {
            case .text: return try text(value).map(FieldValue.text)
            case .check: return try name(value).map(FieldValue.checkboxState)
            case .radio:
                guard let choice = try name(value), choice != "Off" else { return nil }
                return .radio(choice)
            case .choice:
                if mode == .combo { return try text(value).map(FieldValue.combo) }
                if case .array(let selected) = try syntax.resolve(value) {
                    return .list(try selected.map { item in guard let id = try text(item) else { throw refused }; return id })
                }
                return try text(value).map { .list([$0]) }
            case .signature:
                _ = try syntax.dictionary(value)
                return nil
            }
        }

        func normalized(_ requested: FieldValue, field: Field) throws -> FieldValue {
            let prior = field.value
            _ = try FormField(fieldID: prior.fieldID, fullyQualifiedName: prior.fullyQualifiedName, type: prior.type,
                widgets: prior.widgets, choiceMode: prior.choiceMode, flags: prior.flags, options: prior.options,
                groupID: prior.groupID, defaultValue: prior.defaultValue, currentValue: requested)
            switch requested {
            case .checkbox(let isOn):
                guard let on = prior.options.first else { throw refused }
                return .checkboxState(isOn ? on.id : "Off")
            case .list(let ids): return .list(prior.options.map(\.id).filter { ids.contains($0) })
            case .text(let value):
                if let maximum = try integer(field.inherited[key("MaxLen")]) {
                    guard maximum > 0, value.utf16.count <= maximum else { throw refused }
                }
                return requested
            default: return requested
            }
        }

        func update(_ field: Field, value: FieldValue, using editor: inout Editor) throws {
            let selected: Value
            let indices: Value?
            switch value {
            case .checkboxState(let export), .radio(let export): selected = pdfName(export); indices = nil
            case .text(let text), .combo(let text): selected = try pdfText(text); indices = nil
            case .list(let ids):
                if field.value.choiceMode == .singleSelectList, let first = ids.first {
                    selected = try pdfText(first)
                } else {
                    selected = .array(try ids.map(pdfText))
                }
                indices = .array(field.value.options.enumerated().compactMap { offset, option in
                    ids.contains(option.id) ? .number(String(offset)) : nil
                })
            default: throw refused
            }
            editor.update(field.reference, original: field.dictionary) { dictionary in
                dictionary[key("V")] = selected
                if field.value.type == .choice { dictionary[key("I")] = indices }
            }
            for widget in field.widgets {
                try safePoint()
                if let on = widget.on, case .name(let active) = selected {
                    editor.update(widget.reference, original: widget.dictionary) { $0[key("AS")] = active == key(on) ? .name(active) : pdfName("Off") }
                } else {
                    var appearances: DictionaryValue = [:]
                    if let ap = widget.dictionary[key("AP")], case .dictionary(let previous) = try syntax.resolve(ap) { appearances = previous }
                    let normal = try appearance(field, widget: widget, value: value)
                    let identifier = Reference(object: entries.count + 1 + editor.added.count, generation: 0)
                    editor.added.append(normal)
                    appearances[key("N")] = .reference(identifier)
                    editor.update(widget.reference, original: widget.dictionary) { $0[key("AP")] = .dictionary(appearances) }
                }
            }
        }

        private func appearance(_ field: Field, widget: Widget, value: FieldValue) throws -> Value {
            guard widget.dictionary[key("MK")] == nil, widget.dictionary[key("BS")] == nil,
                  widget.dictionary[key("Border")] == nil,
                  (try integer(field.inherited[key("Q")]) ?? 0) == 0 else { throw refused }
            let defaults = (try text(field.inherited[key("DA")]) ?? "/Helv 12 Tf 0 g").split(whereSeparator: \.isWhitespace)
            guard defaults.count == 5, defaults[0] == "/Helv", defaults[2] == "Tf", defaults[3] == "0", defaults[4] == "g",
                  let authoredSize = Double(defaults[1]), authoredSize.isFinite, authoredSize >= 0 else { throw refused }
            if field.value.type == .text {
                guard field.flags & ((1 << 13) | (1 << 20) | (1 << 24) | (1 << 25)) == 0 else { throw refused }
            }
            let width = widget.bounds.width, height = widget.bounds.height
            guard width > 4, height > 4, width <= 100_000, height <= 100_000 else { throw refused }
            let rows: [(String, Bool)]
            switch value {
            case .text(let text):
                let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
                guard field.value.flags.multiline || lines.count == 1 else { throw refused }
                rows = lines.map { ($0, false) }
            case .combo(let id):
                guard let option = field.value.options.first(where: { $0.id == id }) else { throw refused }
                rows = [(option.label, false)]
            case .list(let ids):
                guard (try integer(field.dictionary[key("TI")]) ?? 0) == 0 else { throw refused }
                rows = field.value.options.map { ($0.label, ids.contains($0.id)) }
            default: throw refused
            }
            let size = min(authoredSize == 0 ? 12 : authoredSize, (height - 4) / 1.25)
            guard size >= 1 else { throw refused }
            let heightPerRow = size * 1.25
            let visible = Int((height - 4) / heightPerRow)
            if field.value.type == .text, rows.count > visible { throw refused }
            guard !rows.dropFirst(visible).contains(where: { $0.1 }) else { throw refused }
            var program = "q 0 0 \(decimal(width)) \(decimal(height)) re W n\n"
            for (index, row) in rows.prefix(visible).enumerated() {
                guard let encoded = row.0.data(using: .windowsCP1252, allowLossyConversion: false) else { throw refused }
                let top = height - 2 - Double(index) * heightPerRow
                if row.1 {
                    program += "0.12 0.31 0.68 rg 1 \(decimal(top - heightPerRow)) \(decimal(width - 2)) \(decimal(heightPerRow)) re f 1 g\n"
                } else { program += "0 g\n" }
                program += "BT /Helv \(decimal(size)) Tf 2 \(decimal(top - size)) Td <\(hex(encoded))> Tj ET\n"
            }
            let stream = Data((program + "Q\n").utf8)
            let font: Value = .dictionary([key("Type"): pdfName("Font"), key("Subtype"): pdfName("Type1"),
                key("BaseFont"): pdfName("Helvetica"), key("Encoding"): pdfName("WinAnsiEncoding")])
            return .stream([key("Type"): pdfName("XObject"), key("Subtype"): pdfName("Form"),
                key("BBox"): .array([.number("0"), .number("0"), .number(decimal(width)), .number(decimal(height))]),
                key("Resources"): .dictionary([key("Font"): .dictionary([key("Helv"): font])]),
                key("Length"): .number(String(stream.count))], stream)
        }

        func verify(_ candidate: File, edits: Editor, selected: Field, expected: FieldValue) throws {
            guard candidate.entries.count == entries.count + edits.added.count,
                  candidate.fields.count == fields.count else { throw refused }
            try verifyGraph(candidate.syntax, edits: edits)
            for (before, after) in zip(fields, candidate.fields) {
                if before.reference == selected.reference {
                    let field = before.value
                    let compare = try FormField(fieldID: field.fieldID, fullyQualifiedName: field.fullyQualifiedName, type: field.type,
                        widgets: field.widgets, choiceMode: field.choiceMode, flags: field.flags, options: field.options,
                        groupID: field.groupID, defaultValue: field.defaultValue, currentValue: expected,
                        appearanceState: .stored)
                    guard after.value == compare else { throw refused }
                } else if before.value != after.value { throw refused }
            }
        }

        private func verifyGraph(_ candidate: T035PDFSyntax, edits: Editor) throws {
            var trailer = syntax.trailer
            trailer[key("Size")] = .number(String(entries.count + 1 + edits.added.count))
            guard candidate.trailer == trailer else { throw refused }
            for entry in entries {
                try safePoint()
                let value: Value
                if let edit = edits.values[entry.reference] { value = .dictionary(edit) }
                else { value = try syntax.object(entry.reference) }
                guard try candidate.object(entry.reference) == value else { throw refused }
            }
            for (index, value) in edits.added.enumerated() {
                guard try candidate.object(Reference(object: entries.count + 1 + index, generation: 0)) == value else { throw refused }
            }
        }

        @discardableResult
        func readBack(_ bytes: Data, changedText: Reference?) throws -> PDFDocument {
            try safePoint()
            guard let document = PDFDocument(data: bytes), !document.isLocked,
                  document.pageCount == manifest.pageIDs.count else { throw refused }
            var byPage: [Int: [(Field, Widget)]] = [:]
            for field in fields { for widget in field.widgets { byPage[widget.page, default: []].append((field, widget)) } }
            for index in manifest.pageIDs.indices {
                try safePoint()
                guard let page = document.page(at: index) else { throw refused }
                var remaining = page.annotations.filter { $0.type == "Widget" || $0.type == "/Widget" }
                for (field, widget) in byPage[index] ?? [] {
                    let bounds = widget.bounds
                    let rect = CGRect(x: bounds.x, y: bounds.y, width: bounds.width, height: bounds.height)
                    let name = field.value.fullyQualifiedName
                    let partial = name.split(separator: ".").last.map(String.init)
                    guard let match = remaining.firstIndex(where: { annotation in
                        annotation.bounds == rect && (annotation.fieldName == nil || annotation.fieldName == name || annotation.fieldName == partial)
                        && (field.reference != changedText || annotation.widgetStringValue.map(FieldValue.text) == field.value.currentValue)
                    }) else { throw refused }
                    remaining.remove(at: match)
                }
                guard remaining.isEmpty else { throw refused }
            }
            return document
        }

        private func rectangle(_ value: Value) throws -> PDFRect {
            let coordinates = try syntax.array(value).map { value -> Double in
                guard case .number(let token) = try syntax.resolve(value), let value = Double(token), value.isFinite else { throw refused }
                return value
            }
            guard coordinates.count == 4, coordinates[0] < coordinates[2], coordinates[1] < coordinates[3] else { throw refused }
            return PDFRect(x: coordinates[0], y: coordinates[1], width: coordinates[2] - coordinates[0], height: coordinates[3] - coordinates[1])
        }

        private func text(_ value: Value?) throws -> String? {
            guard let value else { return nil }
            guard case .string(let bytes) = try syntax.resolve(value) else { throw refused }
            if bytes.starts(with: [0xfe, 0xff]) || bytes.starts(with: [0xff, 0xfe]) {
                let payload = bytes.dropFirst(2)
                let encoding: String.Encoding = bytes.first == 0xfe ? .utf16BigEndian : .utf16LittleEndian
                // Do not accept a decoded alias when Foundation drops an incomplete code unit.
                guard payload.count.isMultiple(of: 2), let string = String(data: payload, encoding: encoding),
                      let encoded = string.data(using: encoding), encoded.elementsEqual(payload) else { throw refused }
                return string
            }
            guard let string = String(data: bytes, encoding: .ascii) else { throw refused }
            return string
        }

        private func name(_ value: Value?) throws -> String? {
            guard let value else { return nil }
            guard case .name(let bytes) = try syntax.resolve(value), let name = String(data: bytes, encoding: .utf8) else { throw refused }
            return name
        }

        private func integer(_ value: Value?) throws -> Int? {
            guard let value else { return nil }
            guard let integer = try syntax.integer(syntax.resolve(value)) else { throw refused }
            return integer
        }

        private func id(_ reference: Reference, kind: String) -> UUID {
            let seed = "\(revision.revisionID.rawValue.uuidString):\(revision.contentHash):\(kind):\(reference.object):\(reference.generation)"
            let hash = Array(SHA256.hash(data: Data(seed.utf8)))
            return UUID(uuid: (hash[0], hash[1], hash[2], hash[3], hash[4], hash[5], hash[6], hash[7],
                hash[8], hash[9], hash[10], hash[11], hash[12], hash[13], hash[14], hash[15]))
        }

        private static func offsets(_ bytes: Data) throws -> ([(reference: Reference, offset: Int)], Int) {
            guard let marker = bytes.range(of: key("startxref"), options: .backwards),
                  let offset = String(decoding: bytes[marker.upperBound...], as: UTF8.self)
                    .split(whereSeparator: \.isWhitespace).first.flatMap({ Int($0) }),
                  offset >= 0, offset < marker.lowerBound else { throw refused }
            let section = String(decoding: bytes[offset..<marker.lowerBound], as: UTF8.self)
            let words = section.replacingOccurrences(of: "%[^\\r\\n]*", with: "", options: .regularExpression)
                .split(whereSeparator: { $0.isWhitespace || $0 == "\0" })
            guard words.first == "xref" else { throw refused }
            var index = 1
            var entries: [(reference: Reference, offset: Int)] = []
            while words.indices.contains(index), words[index] != "trailer" {
                guard index + 1 < words.count, let first = Int(words[index]), let count = Int(words[index + 1]),
                      (0...T035PDFSyntax.maximumObjects).contains(first), (1...T035PDFSyntax.maximumObjects + 1).contains(count),
                      index + 2 + count * 3 <= words.count else { throw refused }
                index += 2
                for identifier in first..<(first + count) {
                    guard let position = Int(words[index]), let generation = Int(words[index + 1]) else { throw refused }
                    if identifier != 0 { entries.append((Reference(object: identifier, generation: generation), position)) }
                    index += 3
                }
            }
            guard !entries.isEmpty, words.indices.contains(index), words[index] == "trailer" else { throw refused }
            return (entries.sorted { $0.offset < $1.offset }, offset)
        }

        func write(_ edits: [Reference: DictionaryValue], added: [Value], byteLimit: Int64) throws -> Data {
            guard let first = entries.first else { throw refused }
            var output = Data(bytes[..<first.offset])
            var table: [Int: (offset: Int, generation: Int)] = [:]
            func append(_ string: String) { output.append(contentsOf: string.utf8) }
            func record(_ reference: Reference, _ value: Value) {
                append("\(reference.object) \(reference.generation) obj\n")
                output.append(serialize(value))
                append("\nendobj\n")
            }
            for (index, entry) in entries.enumerated() {
                try safePoint()
                table[entry.reference.object] = (output.count, entry.reference.generation)
                if let replacement = edits[entry.reference] { record(entry.reference, .dictionary(replacement)) }
                else {
                    let end = index + 1 < entries.count ? entries[index + 1].offset : xref
                    guard end > entry.offset else { throw refused }
                    output.append(bytes[entry.offset..<end])
                }
                guard output.count <= byteLimit else { throw OperationError(code: .resourceLimit) }
            }
            for (index, value) in added.enumerated() {
                try safePoint()
                let identifier = entries.count + 1 + index
                table[identifier] = (output.count, 0)
                record(Reference(object: identifier, generation: 0), value)
                guard output.count <= byteLimit else { throw OperationError(code: .resourceLimit) }
            }
            let start = output.count
            let size = table.count + 1
            append("xref\n0 \(size)\n0000000000 65535 f \n")
            for object in 1..<size {
                guard let entry = table[object] else { throw refused }
                append(String(format: "%010lld %05d n \n", Int64(entry.offset), Int32(entry.generation)))
            }
            var trailer = syntax.trailer
            trailer[key("Size")] = .number(String(size))
            append("trailer\n")
            output.append(serialize(.dictionary(trailer)))
            append("\nstartxref\n\(start)\n%%EOF\n")
            guard output.count <= byteLimit else { throw OperationError(code: .resourceLimit) }
            return output
        }
    }

    private static func key(_ value: String) -> Data { Data(value.utf8) }
    private static func pdfName(_ value: String) -> Value { .name(key(value)) }
    private static func pdfText(_ value: String) throws -> Value {
        if let bytes = value.data(using: .ascii, allowLossyConversion: false) { return .string(bytes) }
        guard let bytes = value.data(using: .utf16BigEndian, allowLossyConversion: false) else { throw refused }
        return .string(Data([0xfe, 0xff]) + bytes)
    }
    private static func hex(_ bytes: Data) -> String {
        let digits = Array("0123456789ABCDEF".utf8)
        return String(decoding: bytes.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 15)]] }, as: UTF8.self)
    }
    private static func decimal(_ value: Double) -> String {
        String(format: "%.5f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    private static func serialize(_ value: Value) -> Data {
        switch value {
        case .null: return key("null")
        case .boolean(let bool): return key(bool ? "true" : "false")
        case .number(let number): return key(number)
        case .name(let name):
            let delimiters = Set("#%()/<>[]{}".utf8)
            var bytes = key("/")
            for byte in name {
                if (33...126).contains(byte), !delimiters.contains(byte) { bytes.append(byte) }
                else { bytes.append(key("#" + hex(Data([byte])))) }
            }
            return bytes
        case .string(let string): return key("<" + hex(string) + ">")
        case .reference(let reference): return key("\(reference.object) \(reference.generation) R")
        case .array(let values):
            var bytes = key("[")
            for value in values { bytes.append(32); bytes.append(serialize(value)) }
            bytes.append(key(" ]"))
            return bytes
        case .dictionary(let entries):
            var bytes = key("<<")
            for name in entries.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
                guard let entry = entries[name] else { continue }
                bytes.append(32); bytes.append(serialize(.name(name))); bytes.append(32); bytes.append(serialize(entry))
            }
            bytes.append(key(" >>"))
            return bytes
        case .stream(let dictionary, let stream):
            return serialize(.dictionary(dictionary)) + key("\nstream\n") + stream + key("\nendstream")
        }
    }
}
