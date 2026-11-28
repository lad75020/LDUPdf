import CryptoKit
import Foundation
import PDFKit

nonisolated enum FormService {
    static func inventory(_ bytes: Data, revision: RevisionBinding, manifest: PageManifest,
                          safePoint: @escaping () throws -> Void) throws -> FormInventory {
        let input = try File(bytes, revision: revision, manifest: manifest, safePoint: safePoint)
        try input.readBack(bytes, changedText: nil)
        let inventory = try FormInventory(fields: input.fields.map(\.value))
        guard try JSONEncoder().encode(inventory).count <= WorkerTransportCodec.maximumWireBytes - 4096 else {
            throw OperationError(code: .resourceLimit)
        }
        return inventory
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
            let pages = try syntax.pageReferences()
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
            var trailer = syntax.trailer
            trailer[key("Size")] = .number(String(entries.count + 1 + edits.added.count))
            guard candidate.syntax.trailer == trailer, candidate.entries.count == entries.count + edits.added.count,
                  candidate.fields.count == fields.count else { throw refused }
            for entry in entries {
                try safePoint()
                let value: Value
                if let edit = edits.values[entry.reference] { value = .dictionary(edit) }
                else { value = try syntax.object(entry.reference) }
                guard try candidate.syntax.object(entry.reference) == value else { throw refused }
            }
            for (index, value) in edits.added.enumerated() {
                guard try candidate.syntax.object(Reference(object: entries.count + 1 + index, generation: 0)) == value else { throw refused }
            }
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

        func readBack(_ bytes: Data, changedText: Reference?) throws {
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
            if bytes.starts(with: [0xfe, 0xff]), let string = String(data: bytes.dropFirst(2), encoding: .utf16BigEndian) { return string }
            if bytes.starts(with: [0xff, 0xfe]), let string = String(data: bytes.dropFirst(2), encoding: .utf16LittleEndian) { return string }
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
