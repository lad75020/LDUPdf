import Foundation

nonisolated enum FormFieldType: String, Codable, Sendable { case text, check, radio, choice, signature }
nonisolated enum FormAppearanceState: String, Codable, Sendable { case unknown, stored, missing, stale, malformed }
nonisolated enum FormValueAppearance: String, Codable, Sendable { case regenerate }

nonisolated struct FormFieldFlags: Codable, Sendable, Equatable {
    let required: Bool
    let readOnly: Bool
    let multiline: Bool

    init(required: Bool = false, readOnly: Bool = false, multiline: Bool = false) {
        self.required = required
        self.readOnly = readOnly
        self.multiline = multiline
    }

    init(from decoder: any Decoder) throws {
        let fields = try FormValueAdmission.fields(decoder, ["required", "readOnly", "multiline"])
        self.init(required: try fields.value(Bool.self, "required"), readOnly: try fields.value(Bool.self, "readOnly"),
            multiline: try fields.value(Bool.self, "multiline"))
    }
}

nonisolated struct FormFieldOption: Codable, Sendable, Equatable {
    let id: String
    let label: String

    init(id: String, label: String) throws(OperationError) {
        try FormValueAdmission.identifier(id)
        try ReviewAdmission.text(label, limit: 4096, required: false)
        self.id = id
        self.label = label
    }

    init(from decoder: any Decoder) throws {
        let fields = try FormValueAdmission.fields(decoder, ["id", "label"])
        try self.init(id: fields.value(String.self, "id"), label: fields.value(String.self, "label"))
    }
}

nonisolated struct FormWidget: Codable, Sendable, Equatable {
    let widgetID: UUID
    let pageID: PageID
    let bounds: PDFRect
    let radioOptionID: String?

    init(widgetID: UUID, pageID: PageID, bounds: PDFRect, radioOptionID: String? = nil) throws(OperationError) {
        try ReviewAdmission.rect(bounds)
        if let radioOptionID { try FormValueAdmission.identifier(radioOptionID) }
        self.widgetID = widgetID
        self.pageID = pageID
        self.bounds = bounds
        self.radioOptionID = radioOptionID
    }

    init(from decoder: any Decoder) throws {
        let fields = try FormValueAdmission.fields(decoder, ["widgetID", "pageID", "bounds", "radioOptionID"])
        try self.init(widgetID: fields.value(UUID.self, "widgetID"), pageID: ReviewAdmission.page(fields),
            bounds: FormValueAdmission.bounds(fields), radioOptionID: fields.optional(String.self, "radioOptionID"))
    }
}

nonisolated enum FieldValue: Codable, Sendable, Equatable {
    case text(String)
    case checkbox(Bool)
    case checkboxState(String)
    case radio(String)
    case list([String])
    case combo(String)
    case signature(UUID)

    func validate() throws(OperationError) {
        switch self {
        case .text(let text): try ReviewAdmission.text(text, limit: 16_384, required: false)
        case .checkbox, .signature: break
        case .checkboxState(let id), .radio(let id), .combo(let id): try FormValueAdmission.identifier(id)
        case .list(let ids):
            try FormValueAdmission.unique(ids, limit: FormValueAdmission.maximumOptions)
            for id in ids { try FormValueAdmission.identifier(id) }
        }
    }

    init(from decoder: any Decoder) throws {
        let (fields, tag) = try FormValueAdmission.tag(decoder, ["text", "checkbox", "radio", "list", "combo", "signature"])
        switch tag.stringValue {
        case "text": self = .text(try fields.decode(String.self, forKey: tag))
        case "checkbox":
            if let checked = try? fields.decode(Bool.self, forKey: tag) { self = .checkbox(checked) }
            else { self = .checkboxState(try fields.decode(String.self, forKey: tag)) }
        case "radio": self = .radio(try fields.decode(String.self, forKey: tag))
        case "list": self = .list(try FormValueAdmission.array(String.self, in: fields, key: "list", limit: FormValueAdmission.maximumOptions))
        case "combo": self = .combo(try fields.decode(String.self, forKey: tag))
        default: self = .signature(try fields.decode(UUID.self, forKey: tag))
        }
        try validate()
    }

    func encode(to encoder: any Encoder) throws {
        try validate()
        var fields = encoder.container(keyedBy: FoundationValueKey.self)
        switch self {
        case .text(let value): try fields.encode(value, forKey: .init("text"))
        case .checkbox(let value): try fields.encode(value, forKey: .init("checkbox"))
        case .checkboxState(let value): try fields.encode(value, forKey: .init("checkbox"))
        case .radio(let value): try fields.encode(value, forKey: .init("radio"))
        case .list(let value): try fields.encode(value, forKey: .init("list"))
        case .combo(let value): try fields.encode(value, forKey: .init("combo"))
        case .signature(let value): try fields.encode(value, forKey: .init("signature"))
        }
    }
}

nonisolated enum FormChoiceMode: String, Codable, Sendable {
    case combo, singleSelectList, multiSelectList
}

nonisolated struct FormField: Codable, Sendable, Equatable {
    let fieldID: UUID
    let fullyQualifiedName: String
    let type: FormFieldType
    let choiceMode: FormChoiceMode?
    let widgets: [FormWidget]
    let flags: FormFieldFlags
    let options: [FormFieldOption]
    let groupID: UUID?
    let defaultValue: FieldValue?
    let currentValue: FieldValue?
    let appearanceState: FormAppearanceState

    init(fieldID: UUID, fullyQualifiedName: String, type: FormFieldType, widgets: [FormWidget],
         choiceMode: FormChoiceMode? = nil, flags: FormFieldFlags = .init(), options: [FormFieldOption] = [], groupID: UUID? = nil,
         defaultValue: FieldValue? = nil, currentValue: FieldValue? = nil,
         appearanceState: FormAppearanceState = .unknown) throws(OperationError) {
        try FormValueAdmission.name(fullyQualifiedName)
        guard widgets.count <= FormValueAdmission.maximumWidgets, options.count <= FormValueAdmission.maximumOptions else {
            throw OperationError(code: .resourceLimit)
        }
        try FormValueAdmission.unique(widgets.map(\.widgetID), limit: FormValueAdmission.maximumWidgets, required: true)
        try FormValueAdmission.unique(options.map(\.id), limit: FormValueAdmission.maximumOptions)
        let ids = Set(options.map(\.id))
        guard (type == .choice) == (choiceMode != nil) else { throw OperationError(code: .unsupportedContent) }
        guard !flags.multiline || type == .text else { throw OperationError(code: .unsupportedContent) }
        if type == .radio {
            let widgetOptions = widgets.compactMap(\.radioOptionID)
            guard groupID != nil, widgetOptions.count == widgets.count, Set(widgetOptions) == ids,
                  !ids.contains("Off") else { throw OperationError(code: .unsupportedContent) }
            try FormValueAdmission.unique(widgetOptions, limit: FormValueAdmission.maximumWidgets)
        } else {
            guard groupID == nil, widgets.allSatisfy({ $0.radioOptionID == nil }) else {
                throw OperationError(code: .unsupportedContent)
            }
        }
        switch type {
        case .text, .signature:
            guard ids.isEmpty else { throw OperationError(code: .unsupportedContent) }
        case .check:
            guard ids.count <= 1, !ids.contains("Off") else { throw OperationError(code: .unsupportedContent) }
        case .choice, .radio:
            guard !ids.isEmpty else { throw OperationError(code: .unsupportedContent) }
        }
        for value in [defaultValue, currentValue].compactMap({ $0 }) {
            try Self.validate(value, for: type, choiceMode: choiceMode, options: ids)
        }
        self.fieldID = fieldID
        self.fullyQualifiedName = fullyQualifiedName
        self.type = type
        self.choiceMode = choiceMode
        self.widgets = widgets
        self.flags = flags
        self.options = options
        self.groupID = groupID
        self.defaultValue = defaultValue
        self.currentValue = currentValue
        self.appearanceState = appearanceState
    }

    private static func validate(_ value: FieldValue, for type: FormFieldType, choiceMode: FormChoiceMode?, options: Set<String>) throws(OperationError) {
        try value.validate()
        switch (type, value) {
        case (.text, .text), (.check, .checkbox), (.signature, .signature): return
        case (.check, .checkboxState(let id)) where id == "Off" || options.contains(id): return
        case (.radio, .radio(let id)) where options.contains(id): return
        case (.choice, .combo(let id)) where choiceMode == .combo && options.contains(id): return
        case (.choice, .list(let ids)) where choiceMode == .multiSelectList || (choiceMode == .singleSelectList && ids.count <= 1):
            guard Set(ids).isSubset(of: options) else { throw OperationError(code: .unsupportedContent) }
        default: throw OperationError(code: .unsupportedContent)
        }
    }

    init(from decoder: any Decoder) throws {
        let fields = try FormValueAdmission.fields(decoder, ["fieldID", "fullyQualifiedName", "type", "widgets", "flags", "options",
            "groupID", "defaultValue", "currentValue", "appearanceState", "choiceMode"])
        try self.init(fieldID: fields.value(UUID.self, "fieldID"), fullyQualifiedName: fields.value(String.self, "fullyQualifiedName"),
            type: fields.value(FormFieldType.self, "type"),
            widgets: FormValueAdmission.array(FormWidget.self, in: fields, key: "widgets", limit: FormValueAdmission.maximumWidgets),
            choiceMode: fields.optional(FormChoiceMode.self, "choiceMode"),
            flags: fields.value(FormFieldFlags.self, "flags"),
            options: FormValueAdmission.array(FormFieldOption.self, in: fields, key: "options", limit: FormValueAdmission.maximumOptions),
            groupID: fields.optional(UUID.self, "groupID"), defaultValue: fields.optional(FieldValue.self, "defaultValue"),
            currentValue: fields.optional(FieldValue.self, "currentValue"), appearanceState: fields.value(FormAppearanceState.self, "appearanceState"))
    }
}

nonisolated struct FormInventory: Codable, Sendable, Equatable {
    let fields: [FormField]
    let flattenAnnotations: FormFlattenAnnotationCatalog?

    init(fields: [FormField], flattenAnnotations: FormFlattenAnnotationCatalog? = nil) throws(OperationError) {
        guard fields.count <= FormValueAdmission.maximumFields,
              fields.reduce(0, { $0 + $1.widgets.count }) <= FormValueAdmission.maximumInventoryWidgets else {
            throw OperationError(code: .resourceLimit)
        }
        try FormValueAdmission.unique(fields.map(\.fieldID), limit: FormValueAdmission.maximumFields)
        try FormValueAdmission.unique(fields.map(\.fullyQualifiedName), limit: FormValueAdmission.maximumFields)
        try FormValueAdmission.unique(fields.compactMap(\.groupID), limit: FormValueAdmission.maximumFields)
        try FormValueAdmission.unique(fields.flatMap { $0.widgets.map(\.widgetID) }, limit: FormValueAdmission.maximumInventoryWidgets)
        self.fields = fields
        self.flattenAnnotations = flattenAnnotations
    }

    init(from decoder: any Decoder) throws {
        let fields = try FormValueAdmission.fields(decoder, ["fields", "flattenAnnotations"])
        try self.init(fields: FormValueAdmission.array(FormField.self, in: fields, key: "fields", limit: FormValueAdmission.maximumFields),
                      flattenAnnotations: fields.optional(FormFlattenAnnotationCatalog.self, "flattenAnnotations"))
    }
}

nonisolated enum CertificateSignatureStatus: Sendable, Equatable { case unknown, present, valid, invalid }

nonisolated struct CertificateSignatureEvidence: Sendable, Equatable {
    let revisionID: RevisionID
    let status: CertificateSignatureStatus
}

nonisolated enum VisualSignatureReusePolicy: Codable, Sendable, Equatable {
    case ephemeral
    case encryptedOptIn(assetID: UUID)

    init(from decoder: any Decoder) throws {
        let (fields, tag) = try FormValueAdmission.tag(decoder, ["ephemeral", "encryptedOptIn"])
        let payload = try fields.nestedContainer(keyedBy: FoundationValueKey.self, forKey: tag)
        if tag.stringValue == "ephemeral" {
            try FoundationValueAdmission.refuseUnknownKeys(payload, allowed: [])
            self = .ephemeral
        } else {
            try FoundationValueAdmission.refuseUnknownKeys(payload, allowed: ["assetID"])
            self = .encryptedOptIn(assetID: try payload.value(UUID.self, "assetID"))
        }
    }
}

nonisolated struct VisualSignature: Codable, Sendable, Equatable {
    let signatureID: UUID
    let pageID: PageID
    let bounds: PDFRect
    let mark: ReviewVisualMark
    let reusePolicy: VisualSignatureReusePolicy

    init(signatureID: UUID, pageID: PageID, bounds: PDFRect, mark: ReviewVisualMark,
         reusePolicy: VisualSignatureReusePolicy = .ephemeral) throws(OperationError) {
        try ReviewAdmission.rect(bounds)
        self.mark = try VisualSignatureValue(mark: mark).mark
        self.signatureID = signatureID
        self.pageID = pageID
        self.bounds = bounds
        self.reusePolicy = reusePolicy
    }

    init(from decoder: any Decoder) throws {
        let fields = try FormValueAdmission.fields(decoder, ["signatureID", "pageID", "bounds", "mark", "reusePolicy"])
        try self.init(signatureID: fields.value(UUID.self, "signatureID"), pageID: ReviewAdmission.page(fields),
            bounds: FormValueAdmission.bounds(fields), mark: fields.value(ReviewVisualMark.self, "mark"),
            reusePolicy: fields.value(VisualSignatureReusePolicy.self, "reusePolicy"))
    }
}

nonisolated struct FormValueChange: Codable, Sendable, Equatable {
    let field: String
    let value: FieldValue
    let appearance: FormValueAppearance

    init(field: String, value: FieldValue, appearance: FormValueAppearance = .regenerate) throws(OperationError) {
        try FormValueAdmission.name(field)
        try value.validate()
        self.field = field
        self.value = value
        self.appearance = appearance
    }

    init(from decoder: any Decoder) throws {
        let fields = try FormValueAdmission.fields(decoder, ["field", "value", "appearance"])
        try self.init(field: fields.value(String.self, "field"), value: fields.value(FieldValue.self, "value"),
            appearance: fields.value(FormValueAppearance.self, "appearance"))
    }
}

nonisolated struct FormVisualPlacement: Codable, Sendable, Equatable {
    let field: String?
    let signature: VisualSignature

    init(field: String? = nil, signature: VisualSignature) throws(OperationError) {
        if let field { try FormValueAdmission.name(field) }
        guard signature.reusePolicy == .ephemeral else { throw OperationError(code: .unsupportedContent) }
        self.field = field
        self.signature = signature
    }

    init(from decoder: any Decoder) throws {
        let fields = try FormValueAdmission.fields(decoder, ["field", "pageID", "bounds", "mark", "markID"])
        let signature = try VisualSignature(signatureID: fields.value(UUID.self, "markID"), pageID: ReviewAdmission.page(fields),
            bounds: FormValueAdmission.bounds(fields), mark: fields.value(ReviewVisualMark.self, "mark"))
        try self.init(field: fields.optional(String.self, "field"), signature: signature)
    }

    func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: FoundationValueKey.self)
        try fields.encodeIfPresent(field, forKey: .init("field"))
        try fields.encode(signature.pageID, forKey: .init("pageID"))
        try fields.encode(signature.bounds, forKey: .init("bounds"))
        try fields.encode(signature.mark, forKey: .init("mark"))
        try fields.encode(signature.signatureID, forKey: .init("markID"))
    }
}

nonisolated struct CertificateSigningPreparation: Codable, Sendable, Equatable {
    let field: String

    init(field: String) throws(OperationError) {
        try FormValueAdmission.name(field)
        self.field = field
    }

    init(from decoder: any Decoder) throws {
        let fields = try FormValueAdmission.fields(decoder, ["field"])
        try self.init(field: fields.value(String.self, "field"))
    }
}

nonisolated enum FormCommand: Codable, Sendable, Equatable {
    case inventory
    case setValue(FormValueChange)
    case placeVisualSignature(FormVisualPlacement)
    case prepareCertificateSigning(CertificateSigningPreparation)

    init(from decoder: any Decoder) throws {
        let (fields, tag) = try FormValueAdmission.tag(decoder,
            ["inventory", "setValue", "placeVisualSignature", "prepareCertificateSigning"])
        switch tag.stringValue {
        case "inventory":
            let payload = try fields.nestedContainer(keyedBy: FoundationValueKey.self, forKey: tag)
            try FoundationValueAdmission.refuseUnknownKeys(payload, allowed: [])
            self = .inventory
        case "setValue": self = .setValue(try fields.decode(FormValueChange.self, forKey: tag))
        case "placeVisualSignature": self = .placeVisualSignature(try fields.decode(FormVisualPlacement.self, forKey: tag))
        case "prepareCertificateSigning":
            self = .prepareCertificateSigning(try fields.decode(CertificateSigningPreparation.self, forKey: tag))
        default: throw OperationError(code: .unsupportedContent)
        }
    }

    func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: FoundationValueKey.self)
        switch self {
        case .inventory: _ = fields.nestedContainer(keyedBy: FoundationValueKey.self, forKey: .init("inventory"))
        case .setValue(let change): try fields.encode(change, forKey: .init("setValue"))
        case .placeVisualSignature(let placement): try fields.encode(placement, forKey: .init("placeVisualSignature"))
        case .prepareCertificateSigning(let preparation):
            try fields.encode(preparation, forKey: .init("prepareCertificateSigning"))
        }
    }
}

nonisolated enum FlattenAppearance: String, Codable, Sendable { case exactStored }
nonisolated enum FlattenAcknowledgedLoss: String, Codable, Sendable { case editability }

nonisolated struct FlattenTarget: Codable, Sendable, Hashable {
    enum Kind: String, Codable, Sendable { case widget, annotation }

    let kind: Kind
    let pageID: PageID
    let field: String?
    let widgetID: UUID?
    let annotationID: UUID?

    init(pageID: PageID, field: String, widgetID: UUID) throws(OperationError) {
        try FormValueAdmission.name(field)
        self.kind = .widget
        self.pageID = pageID
        self.field = field
        self.widgetID = widgetID
        self.annotationID = nil
    }

    init(pageID: PageID, annotationID: UUID) {
        self.kind = .annotation
        self.pageID = pageID
        self.field = nil
        self.widgetID = nil
        self.annotationID = annotationID
    }

    init(from decoder: any Decoder) throws {
        let fields = try FormValueAdmission.fields(decoder, ["kind", "pageID", "field", "widgetID", "annotationID"])
        let pageID = try ReviewAdmission.page(fields)
        switch try fields.value(Kind.self, "kind") {
        case .widget:
            try FoundationValueAdmission.refuseUnknownKeys(fields, allowed: ["kind", "pageID", "field", "widgetID"])
            try self.init(pageID: pageID, field: fields.value(String.self, "field"), widgetID: fields.value(UUID.self, "widgetID"))
        case .annotation:
            try FoundationValueAdmission.refuseUnknownKeys(fields, allowed: ["kind", "pageID", "annotationID"])
            self.init(pageID: pageID, annotationID: try fields.value(UUID.self, "annotationID"))
        }
    }
}

nonisolated struct FormsAnnotationChoice: Codable, Sendable, Equatable {
    let target: FlattenTarget
    let ordinal: Int
    let bounds: PDFRect

    init(target: FlattenTarget, ordinal: Int, bounds: PDFRect) throws(OperationError) {
        let maxX = bounds.x + bounds.width, maxY = bounds.y + bounds.height
        guard target.kind == .annotation, (0..<FormFlattenAnnotationCatalog.maximumAnnotations).contains(ordinal),
              maxX > bounds.x, maxY > bounds.y,
              [bounds.x, bounds.y, maxX, maxY].allSatisfy({ abs($0) <= FormFlattenAnnotationCatalog.maximumCoordinate }) else {
            throw OperationError(code: .unsupportedContent)
        }
        self.target = target
        self.ordinal = ordinal
        self.bounds = bounds
    }

    init(from decoder: any Decoder) throws {
        let fields = try FormValueAdmission.fields(decoder, ["target", "ordinal", "bounds"])
        try self.init(target: fields.value(FlattenTarget.self, "target"), ordinal: fields.value(Int.self, "ordinal"),
                      bounds: FormValueAdmission.bounds(fields))
    }
}

nonisolated struct FormFlattenAnnotationCatalog: Codable, Sendable, Equatable {
    static let maximumAnnotations = 4096
    static let maximumCoordinate = 100_000.0

    let choices: [FormsAnnotationChoice]
    let isComplete: Bool

    init(choices: [FormsAnnotationChoice], isComplete: Bool) throws(OperationError) {
        try FormValueAdmission.unique(choices.compactMap(\.target.annotationID), limit: Self.maximumAnnotations)
        var ordinals: [PageID: Set<Int>] = [:]
        for choice in choices {
            guard ordinals[choice.target.pageID, default: []].insert(choice.ordinal).inserted else {
                throw OperationError(code: .unsupportedContent)
            }
        }
        self.choices = choices
        self.isComplete = isComplete
    }

    init(from decoder: any Decoder) throws {
        let fields = try FormValueAdmission.fields(decoder, ["choices", "isComplete"])
        try self.init(choices: FormValueAdmission.array(FormsAnnotationChoice.self, in: fields,
                                                       key: "choices", limit: Self.maximumAnnotations),
                      isComplete: fields.value(Bool.self, "isComplete"))
    }
}

nonisolated struct FlattenConsent: Codable, Sendable, Equatable {
    let selection: [FlattenTarget]
    let revisionID: RevisionID
    let acknowledgedLoss: FlattenAcknowledgedLoss

    init(selection: [FlattenTarget], revisionID: RevisionID, acknowledgedLoss: FlattenAcknowledgedLoss) throws(OperationError) {
        try FormValueAdmission.unique(selection, limit: FormValueAdmission.maximumTargets, required: true)
        try FormValueAdmission.unique(selection.compactMap(\.widgetID), limit: FormValueAdmission.maximumTargets)
        self.selection = selection
        self.revisionID = revisionID
        self.acknowledgedLoss = acknowledgedLoss
    }

    init(from decoder: any Decoder) throws {
        let fields = try FormValueAdmission.fields(decoder, ["selection", "revisionID", "acknowledgedLoss"])
        try self.init(selection: FormValueAdmission.targets(fields),
            revisionID: RevisionID(rawValue: fields.value(FoundationUUIDPayload.self, "revisionID").rawValue),
            acknowledgedLoss: fields.value(FlattenAcknowledgedLoss.self, "acknowledgedLoss"))
    }
}

nonisolated struct FlattenSelectionCommand: Codable, Sendable, Equatable {
    let selection: [FlattenTarget]
    let appearance: FlattenAppearance
    let consent: FlattenConsent

    init(selection: [FlattenTarget], appearance: FlattenAppearance = .exactStored, consent: FlattenConsent) throws(OperationError) {
        guard selection == consent.selection else { throw OperationError(code: .unsupportedContent) }
        self.selection = selection
        self.appearance = appearance
        self.consent = consent
    }

    init(from decoder: any Decoder) throws {
        let fields = try FormValueAdmission.fields(decoder, ["selection", "appearance", "consent"])
        try self.init(selection: FormValueAdmission.targets(fields), appearance: fields.value(FlattenAppearance.self, "appearance"),
            consent: fields.value(FlattenConsent.self, "consent"))
    }
}

private nonisolated enum FormValueAdmission {
    static let maximumFields = 512
    static let maximumWidgets = 128
    static let maximumInventoryWidgets = 2048
    static let maximumOptions = 128
    static let maximumTargets = 256

    static func identifier(_ value: String, limit: Int = 256) throws(OperationError) {
        try ReviewAdmission.text(value, limit: limit)
        guard !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw OperationError(code: .unsupportedContent)
        }
    }

    static func name(_ value: String) throws(OperationError) {
        try identifier(value, limit: 1024)
        guard !value.split(separator: ".", omittingEmptySubsequences: false).contains(where: {
            String($0).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) else { throw OperationError(code: .unsupportedContent) }
    }

    static func unique<Value: Hashable>(_ values: [Value], limit: Int, required: Bool = false) throws(OperationError) {
        guard values.count <= limit else { throw OperationError(code: .resourceLimit) }
        guard (!required || !values.isEmpty), Set(values).count == values.count else {
            throw OperationError(code: .unsupportedContent)
        }
    }

    static func fields(_ decoder: any Decoder, _ allowed: Set<String>) throws -> KeyedDecodingContainer<FoundationValueKey> {
        let fields = try FoundationValueAdmission.container(decoder, keys: allowed)
        try WorkerTransportCodec.refuseNulls(fields)
        return fields
    }

    static func tag(_ decoder: any Decoder, _ allowed: Set<String>) throws -> (KeyedDecodingContainer<FoundationValueKey>, FoundationValueKey) {
        let container = try fields(decoder, allowed)
        guard container.allKeys.count == 1, let tag = container.allKeys.first else { throw OperationError(code: .unsupportedContent) }
        return (container, tag)
    }

    static func bounds(_ payload: KeyedDecodingContainer<FoundationValueKey>) throws -> PDFRect {
        let bounds = try payload.nestedContainer(keyedBy: FoundationValueKey.self, forKey: .init("bounds"))
        try FoundationValueAdmission.refuseUnknownKeys(bounds, allowed: ["x", "y", "width", "height"])
        try WorkerTransportCodec.refuseNulls(bounds)
        return PDFRect(x: try bounds.value(Double.self, "x"), y: try bounds.value(Double.self, "y"),
            width: try bounds.value(Double.self, "width"), height: try bounds.value(Double.self, "height"))
    }

    static func array<Value: Decodable>(_ type: Value.Type, in fields: KeyedDecodingContainer<FoundationValueKey>,
                                        key: String, limit: Int) throws -> [Value] {
        var array = try fields.nestedUnkeyedContainer(forKey: .init(key))
        var values: [Value] = []
        guard (array.count ?? 0) <= limit else { throw OperationError(code: .resourceLimit) }
        while !array.isAtEnd {
            guard values.count < limit else { throw OperationError(code: .resourceLimit) }
            values.append(try array.decode(type))
        }
        return values
    }

    static func targets(_ fields: KeyedDecodingContainer<FoundationValueKey>) throws -> [FlattenTarget] {
        try array(FlattenTarget.self, in: fields, key: "selection", limit: maximumTargets)
    }
}
