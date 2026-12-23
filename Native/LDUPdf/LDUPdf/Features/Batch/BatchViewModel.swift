import Foundation
import Observation
import UniformTypeIdentifiers

@MainActor @Observable final class BatchViewModel {
    private static let requiredOCRRevision = 3

    enum Operation: String, CaseIterable, Identifiable {
        case merge = "Merge"
        case split = "Split"
        case compress = "Compress"
        case ocr = "OCR"
        case convert = "Convert"
        case presentation = "Add Presentation"
        case removePresentation = "Remove Presentation"
        case insert = "Insert"
        case move = "Move"
        case create = "Create"
        case encrypt = "Encrypt"

        var usesPageTarget: Bool { self == .insert || self == .move }

        var id: Self { self }
    }

    enum CompressionPreset: String, CaseIterable {
        case lossless = "Lossless"
        case lossy = "Lossy"
    }

    struct PresentationSettings {
        static let kinds: [PresentationKindValue] = [.watermark, .background, .header, .footer, .bates]

        var kind = PresentationKindValue.watermark
        var text = ""
        var red = "1"
        var green = "1"
        var blue = "1"
        var prefix = ""
        var start = "1"
        var digits = "4"

        func command() throws -> BatchOperation {
            let command: BatchOperation
            switch kind {
            case .watermark, .header, .footer:
                guard !text.isEmpty, text.utf8.count <= 4096,
                      text.utf8.allSatisfy({ (32...126).contains($0) }) else {
                    throw OperationError(code: .unsupportedContent)
                }
                switch kind {
                case .header: command = .addHeader(text: text)
                case .footer: command = .addFooter(text: text)
                default: command = .addWatermark(text: text)
                }
            case .background:
                guard let red = Double(red), let green = Double(green), let blue = Double(blue) else {
                    throw OperationError(code: .unsupportedContent)
                }
                command = .addBackground(sRGB: [red, green, blue])
            case .bates:
                guard let start = Int(start), let digits = Int(digits), prefix.utf8.count <= 64,
                      prefix.utf8.allSatisfy({ (32...126).contains($0) }) else {
                    throw OperationError(code: .unsupportedContent)
                }
                command = .addBates(prefix: prefix, start: start, digits: digits)
            case .pageNumber:
                throw OperationError(code: .unsupportedContent)
            }
            try command.validate()
            return command
        }

        func spec(pages: [PageID], command: BatchOperation) throws -> PresentationSpecValue {
            let value: String
            var color = PDFColorValue(red: 0, green: 0, blue: 0, alpha: 1)
            var numbering: (prefix: String, start: Int, digits: Int)?
            switch command {
            case .addWatermark(let text), .addHeader(let text), .addFooter(let text):
                value = text
            case .addBackground(let channels):
                value = ""
                guard channels.count == 3 else { throw OperationError(code: .unsupportedContent) }
                color = .init(red: channels[0], green: channels[1], blue: channels[2], alpha: 1)
            case .addBates(let prefix, let start, let digits):
                value = ""
                guard !start.addingReportingOverflow(pages.count - 1).overflow else {
                    throw OperationError(code: .resourceLimit)
                }
                numbering = (prefix, start, digits)
            default:
                throw OperationError(code: .unsupportedContent)
            }
            let spec = PresentationSpecValue(elementID: UUID(), kind: kind, pageIDs: pages, value: value,
                style: kind == .background ? nil : .init(fontName: "Helvetica", fontSize: 12, color: nil, alignment: .left),
                color: color, opacity: 1, position: nil, batesPrefix: numbering?.prefix,
                batesSuffix: numbering == nil ? nil : "", batesStart: numbering?.start, batesPadding: numbering?.digits)
            try spec.validate()
            return spec
        }
    }

    struct CompressionReview {
        let inputID: UUID
        let inputName: String
        let destination: URL
        let preview: CompressionPreview
        let settings: LossyCompressionSettings
        let image: CompressionPreview.ImageLoss
    }

    struct SplitRange: Identifiable {
        let id = UUID()
        var text: String {
            didSet { if text != oldValue { destination = nil } }
        }
        var destination: FileAccessSelection?
    }

    struct InsertTarget: Equatable {
        let name: String
        let source: OperationSourceBinding
        let maximumOffset: Int
    }

    struct PresentationRemoval {
        var page = "1"
        var x = ""
        var y = ""
        var hits: [ImportedPresentationSelector] = []
        var selected: ImportedPresentationSelector?
        var inspected = false

        func query(pages: [PageID]) -> (PageID, PDFPoint)? {
            guard let pageNumber = Int(page), pageNumber > 0, pages.indices.contains(pageNumber - 1),
                  let x = Double(x), let y = Double(y), x.isFinite, y.isFinite else { return nil }
            return (pages[pageNumber - 1], PDFPoint(x: x, y: y))
        }

        func element(id: UUID, kind: PresentationKindValue, source: OperationSourceBinding) throws -> PresentationElement {
            guard let selected, hits.contains(selected) else { throw OperationError(code: .unsupportedContent) }
            let bates = kind == .bates
            // For an imported removal, the observed selector identifies the
            // primitive. The spec carries the user's kind, with no authored draw.
            let spec = PresentationSpecValue(elementID: id, kind: kind, pageIDs: [selected.selector.token.pageID],
                value: "", style: nil, color: nil, opacity: 1, position: nil,
                batesPrefix: bates ? "" : nil, batesSuffix: bates ? "" : nil,
                batesStart: bates ? 0 : nil, batesPadding: bates ? 1 : nil)
            return try .init(spec: spec, binding: source, origin: .imported(selectors: [selected.selector]))
        }
    }

    struct Input: Identifiable {
        let id: UUID
        let name: String
        let source: OperationSourceBinding
        let pages: [PageID]
        fileprivate(set) var ocrRange = ""
        fileprivate(set) var removal = PresentationRemoval()
        fileprivate(set) var conversionRange = "1" {
            didSet { if conversionRange != oldValue { destination = nil } }
        }
        fileprivate(set) var presentationRange = "" {
            didSet { if presentationRange != oldValue { destination = nil } }
        }
        fileprivate(set) var insertRange = "" {
            didSet {
                if insertRange != oldValue {
                    destination = nil
                    moveTargetOutput = nil
                }
            }
        }
        fileprivate(set) var moveTargetOutput: FileAccessSelection?
        fileprivate(set) var splitRanges = [SplitRange(text: "1")]
        var range: String {
            get { splitRanges[0].text }
            set { splitRanges[0].text = newValue }
        }
        var destination: FileAccessSelection? {
            get { splitRanges[0].destination }
            set { splitRanges[0].destination = newValue }
        }

        init(id: UUID = UUID(), name: String, source: OperationSourceBinding, pages: [PageID]) {
            self.id = id
            self.name = name
            self.source = source
            self.pages = pages
        }

        func splitSelection() throws -> BatchPageSelection {
            var remaining = PageOperationLimits.maximumPages
            let ranges = try splitRanges.map { range in
                let ordinals = try PagesRangeInput.ordinals(range.text, count: pages.count)
                guard ordinals.count <= remaining else { throw OperationError(code: .resourceLimit) }
                remaining -= ordinals.count
                return ordinals.map { pages[$0] }
            }
            let selection = BatchPageSelection.ranges(ranges)
            try selection.validate()
            return selection
        }

        var splitDestinationsHaveUniqueNames: Bool {
            let names = splitRanges.compactMap { $0.destination?.selectedOutputURL?.lastPathComponent }
            return Set(names).count == names.count
        }

        func ocrSelection() throws -> BatchPageSelection {
            let ordinals = try ExportControls.pages(ocrRange, count: pages.count, limit: 32)
            let selection = BatchPageSelection.pages(ordinals.map { pages[$0] })
            try selection.validate()
            return selection
        }

        func conversionSelection(limit: Int) throws -> BatchPageSelection {
            let ordinals = try ExportControls.pages(conversionRange, count: pages.count, limit: limit)
            let selection = BatchPageSelection.pages(ordinals.map { pages[$0] })
            try selection.validate()
            return selection
        }

        func insertSelection(isMove: Bool = false) throws -> BatchPageSelection {
            let ordinals = try PagesRangeInput.ordinals(insertRange, count: pages.count)
            guard !isMove || ordinals.count < pages.count else { throw OperationError(code: .unsupportedContent) }
            let selection = BatchPageSelection.pages(ordinals.map { pages[$0] })
            try selection.validate()
            return selection
        }

        func presentationPages() throws -> [PageID] {
            guard (1...64).contains(pages.count),
                  try PagesRangeInput.ordinals(presentationRange, count: pages.count).elementsEqual(pages.indices) else {
                throw OperationError(code: .unsupportedContent)
            }
            return pages
        }
    }

    struct FollowUp {
        let name: String
        let ledger: BatchLedger
    }

    struct CreateInput: Identifiable {
        let id = UUID()
        let name: String
        var item: PDFCreationViewModel.Item?
        var width = "612"
        var height = "792"
        var destination: FileAccessSelection?

        @MainActor func intent() throws -> PDFCreationCoordinator.Input {
            if let item { return .selected(try PDFCreationViewModel.selected(item)) }
            return try PDFCreationViewModel.blank(width: width, height: height)
        }
    }

    private(set) var createInputs: [CreateInput] = []
    private(set) var createResults: [FileResult]?
    var createAggregate: BatchLedger.Aggregate? { createResults.map { Self.summarizeCreate($0) } }
    var hasResults: Bool { ledger != nil || createResults != nil }

    var visible = false
    var operation: Operation = .merge {
        didSet {
            guard operation != oldValue else { return }
            mergeDestination = nil
            insertTarget = nil
            insertPosition = ""
            removalKind = nil
            for index in inputs.indices {
                if operation == .encrypt || oldValue == .encrypt {
                    inputs[index].destination = nil
                }
                inputs[index].moveTargetOutput = nil
                inputs[index].removal = .init()
                for rangeIndex in inputs[index].splitRanges.indices {
                    inputs[index].splitRanges[rangeIndex].destination = nil
                }
            }
        }
    }
    var removalKind: PresentationKindValue? {
        didSet {
            guard operation == .removePresentation, removalKind != oldValue else { return }
            for index in inputs.indices {
                inputs[index].removal.selected = nil
                inputs[index].destination = nil
            }
        }
    }
    private(set) var insertTarget: InsertTarget?
    var insertPosition = "" {
        didSet { if insertPosition != oldValue { clearInsertDestinations() } }
    }
    var insertOffset: Int? {
        guard let insertTarget, let offset = Int(insertPosition),
              (0...insertTarget.maximumOffset).contains(offset) else { return nil }
        return offset
    }

    var mergeName = "merged.pdf" {
        didSet { if mergeName != oldValue { mergeDestination = nil } }
    }
    var compressionPreset: CompressionPreset = .lossless
    var imageQuality = "60"
    var maximumImageDPI = "150"
    var ocrMode: OCRMode = .searchable
    var ocrLanguage = ""
    var presentation = PresentationSettings()
    let fidelityReview = T101PanelOperation()
    static let conversionFormats: [ConversionFormat] = [.png, .jpeg, .gif, .tiff, .docx, .xlsx, .pptx, .rtf, .txt, .xml]
    var conversionFormat: ConversionFormat = .png {
        didSet {
            guard conversionFormat != oldValue else { return }
            for index in inputs.indices { inputs[index].destination = nil }
        }
    }
    var conversionPageLimit: Int { [.png, .jpeg, .gif].contains(conversionFormat) ? 1 : 100 }
    var conversionControls: ExportControls {
        ExportControls(format: conversionFormat, multipage: conversionFormat == .tiff)
    }
    private(set) var checkingOCRLanguages = false
    private(set) var checkedOCRLanguages = false
    private var ocrCapabilities: T101OCRLanguages?
    private(set) var compressionReview: CompressionReview?
    @ObservationIgnored private var compressionDecision: CheckedContinuation<Bool, Never>?
    private(set) var inputs: [Input]
    private(set) var mergeDestination: FileAccessSelection?
    private(set) var ledger: BatchLedger?
    private(set) var followUps: [FollowUp] = []
    private(set) var error: String?
    private(set) var submissionFailed = false
    private(set) var choosing = false
    private(set) var running = false
    private(set) var cancelling = false
    @ObservationIgnored private var submission: Task<Void, Never>?

    init(inputs: [Input] = [], mergeDestination: FileAccessSelection? = nil, ledger: BatchLedger? = nil,
         operation: Operation = .merge) {
        self.operation = operation
        self.inputs = inputs
        self.ledger = ledger
        mergeName = mergeDestination?.selectedOutputURL?.lastPathComponent ?? "merged.pdf"
        self.mergeDestination = mergeDestination
    }

    private(set) var activeInputID: UUID?
    var activeInputName: String? {
        if operation == .create { return createInputs.first { $0.id == activeInputID }?.name }
        return inputs.first { $0.id == activeInputID }?.name
    }

    var isBusy: Bool { choosing || running }
    var inputLimit: Int { operation == .merge ? PageOperationLimits.maximumSources : BatchValueAdmission.maximumInputs }
    var runtimeOCRLanguages: [String] { (ocrCapabilities?.runtime ?? []).sorted() }
    private var canRunOCR: Bool {
        guard let ocrCapabilities, ocrCapabilities.runtime.contains(ocrLanguage) else { return false }
        let certified = ocrMode == .searchable ? ocrCapabilities.searchable : ocrCapabilities.editable
        return certified.contains(ocrLanguage)
    }
    var ocrLanguageStatus: String? {
        guard checkedOCRLanguages else { return nil }
        guard ocrCapabilities != nil else { return "OCR provider or required Vision revision is unavailable." }
        guard runtimeOCRLanguages.contains(ocrLanguage) else {
            return "The selected OCR language is outside the supported scope or unavailable from Vision."
        }
        return canRunOCR ? "Language certified for this mode." : "The selected OCR language is not certified for this mode."
    }
    var compressionSettings: CompressionSettings? {
        guard compressionPreset == .lossy else { return .lossless }
        guard let percent = Int(imageQuality), let dpi = Int(maximumImageDPI),
              let settings = try? LossyCompressionSettings(imageQuality: Double(percent) / 100,
                                                          maximumImageDPI: dpi) else { return nil }
        return .lossy(settings)
    }

    var canStart: Bool {
        guard !isBusy, !hasResults, !submissionFailed else { return false }
        if operation != .create, (inputs.isEmpty || inputs.count > inputLimit) { return false }
        switch operation {
        case .create:
            return !createInputs.isEmpty && createInputs.allSatisfy {
                $0.destination?.selectedOutputURL != nil && (try? $0.intent()) != nil
            }
        case .merge: return inputs.count >= 2 && mergeDestination != nil
        case .insert, .move:
            guard let insertTarget, insertOffset != nil else { return false }
            return inputs.allSatisfy {
                $0.source.sessionID != insertTarget.source.sessionID
                    && $0.destination?.selectedOutputURL != nil
                    && (operation != .move || $0.moveTargetOutput?.selectedOutputURL != nil)
                    && (try? $0.insertSelection(isMove: operation == .move)) != nil
            }
        case .split:
            return splitRangeCount <= ReaderApplicationState.maximumBatchDestinationIDs && inputs.allSatisfy { input in
                input.splitRanges.allSatisfy { $0.destination?.selectedOutputURL != nil }
                    && input.splitDestinationsHaveUniqueNames && (try? input.splitSelection()) != nil
            }
        case .compress: return compressionSettings != nil && inputs.allSatisfy { $0.destination != nil }
        case .encrypt: return inputs.allSatisfy { $0.destination?.selectedOutputURL != nil }
        case .ocr:
            return canRunOCR && inputs.allSatisfy {
                $0.destination?.selectedOutputURL != nil && (try? $0.ocrSelection()) != nil
            }
        case .convert:
            return Self.conversionFormats.contains(conversionFormat) && inputs.allSatisfy {
                $0.destination?.selectedOutputURL != nil && (try? $0.conversionSelection(limit: conversionPageLimit)) != nil
            }
        case .presentation:
            return (try? presentation.command()) != nil && inputs.allSatisfy {
                $0.destination?.selectedOutputURL != nil && (try? $0.presentationPages()) != nil
            }
        case .removePresentation:
            return removalKind != nil && inputs.allSatisfy {
                $0.removal.selected != nil && $0.destination?.selectedOutputURL != nil
            }
        }
    }

    func reset() {
        guard !isBusy else { return }
        ledger = nil
        createResults = nil
        createInputs = []
        followUps = []
        submissionFailed = false
        error = nil
        inputs = []
        operation = .merge
        mergeName = "merged.pdf"
        mergeDestination = nil
        compressionPreset = .lossless
        imageQuality = "60"
        maximumImageDPI = "150"
        ocrMode = .searchable
        ocrLanguage = ""
        checkedOCRLanguages = false
        ocrCapabilities = nil
        conversionFormat = .png
        presentation = PresentationSettings()
    }

    func currentInsertTarget(in window: ReaderWindowState) -> InsertTarget? {
        guard !window.selectionFailed, let document = window.active, document.canRead else { return nil }
        let snapshot = document.model.snapshot
        guard let revision = snapshot.currentRevisionID, snapshot.sourceState == .source,
              !snapshot.permissionSnapshot.encrypted, !snapshot.pageIDs.isEmpty,
              !inputs.contains(where: { $0.source.sessionID == snapshot.sessionID }) else { return nil }
        return .init(name: document.title, source: .init(sessionID: snapshot.sessionID, revisionID: revision),
                     maximumOffset: min(snapshot.pageIDs.count, PageOperationLimits.maximumPages))
    }

    func bindInsertTarget(_ target: InsertTarget) {
        guard !isBusy, ledger == nil, operation.usesPageTarget, target != insertTarget else { return }
        insertTarget = target
        if insertPosition.isEmpty {
            clearInsertDestinations()
        } else {
            insertPosition = ""
        }
    }

    private func clearInsertDestinations() {
        guard operation.usesPageTarget else { return }
        for index in inputs.indices {
            inputs[index].destination = nil
            inputs[index].moveTargetOutput = nil
        }
    }

    func setInsertRange(_ range: String, for id: UUID) {
        guard !isBusy, ledger == nil, operation.usesPageTarget,
              let index = inputs.firstIndex(where: { $0.id == id }) else { return }
        inputs[index].insertRange = range
    }

    func setPresentationRange(_ range: String, for id: UUID) {
        guard !isBusy, ledger == nil, let index = inputs.firstIndex(where: { $0.id == id }) else { return }
        inputs[index].presentationRange = range
    }

    func setRemovalQuery(_ value: String, at field: WritableKeyPath<PresentationRemoval, String>, for id: UUID) {
        guard !isBusy, operation == .removePresentation,
              let index = inputs.firstIndex(where: { $0.id == id }),
              inputs[index].removal[keyPath: field] != value else { return }
        inputs[index].removal[keyPath: field] = value
        clearRemovalHits(at: index)
    }

    private func clearRemovalHits(at index: Int) {
        inputs[index].removal.hits = []
        inputs[index].removal.selected = nil
        inputs[index].removal.inspected = false
        inputs[index].destination = nil
    }

    func inspectRemoval(_ id: UUID, in window: ReaderWindowState) async {
        guard !isBusy, operation == .removePresentation, window.canUseBatchPanels,
              let index = inputs.firstIndex(where: { $0.id == id }),
              let (page, point) = inputs[index].removal.query(pages: inputs[index].pages),
              let service = window.application.service, window.application.beginCommand() else { return }
        let source = inputs[index].source
        choosing = true
        error = nil
        clearRemovalHits(at: index)
        defer {
            window.application.admission.end()
            choosing = false
        }
        do {
            let result = try await service.editor(session: source.sessionID, revision: source.revisionID,
                input: .hit(page: page, point: point, kind: .presentation), operationID: UUID())
            guard case .presentations(let hits) = result else { throw OperationError(code: .verificationFailed) }
            guard operation == .removePresentation, let index = inputs.firstIndex(where: { $0.id == id }) else { return }
            inputs[index].removal.hits = hits
            inputs[index].removal.inspected = true
        } catch { report(error, in: window) }
    }

    func selectRemoval(_ hit: ImportedPresentationSelector, for id: UUID) {
        guard !isBusy, operation == .removePresentation, removalKind != nil,
              let index = inputs.firstIndex(where: { $0.id == id }),
              inputs[index].removal.hits.contains(hit), inputs[index].removal.selected != hit else { return }
        inputs[index].removal.selected = hit
        inputs[index].destination = nil
    }

    func move(_ id: UUID, by offset: Int) {
        guard !isBusy, ledger == nil, let index = inputs.firstIndex(where: { $0.id == id }),
              inputs.indices.contains(index + offset) else { return }
        inputs.swapAt(index, index + offset)
    }

    func remove(_ id: UUID) {
        guard !isBusy, ledger == nil else { return }
        inputs.removeAll { $0.id == id }
    }

    private var splitRangeCount: Int {
        inputs.reduce(0) { $0 + $1.splitRanges.count }
    }

    func canAddSplitRange(to input: Input) -> Bool {
        input.splitRanges.count < min(input.pages.count, PageOperationLimits.maximumPages)
            && splitRangeCount < ReaderApplicationState.maximumBatchDestinationIDs
    }

    func addSplitRange(to id: UUID) {
        guard !isBusy, ledger == nil, operation == .split,
              let index = inputs.firstIndex(where: { $0.id == id }),
              canAddSplitRange(to: inputs[index]) else { return }
        inputs[index].splitRanges.append(.init(text: ""))
    }

    func removeSplitRange(_ rangeID: UUID, from id: UUID) {
        guard !isBusy, ledger == nil, operation == .split,
              let index = inputs.firstIndex(where: { $0.id == id }),
              inputs[index].splitRanges.first?.id != rangeID else { return }
        inputs[index].splitRanges.removeAll { $0.id == rangeID }
    }

    func range(_ rangeID: UUID, for id: UUID) -> String {
        inputs.first(where: { $0.id == id })?.splitRanges.first(where: { $0.id == rangeID })?.text ?? ""
    }

    func setRange(_ text: String, rangeID: UUID, for id: UUID) {
        guard !isBusy, ledger == nil, operation == .split,
              let index = inputs.firstIndex(where: { $0.id == id }),
              let rangeIndex = inputs[index].splitRanges.firstIndex(where: { $0.id == rangeID }) else { return }
        inputs[index].splitRanges[rangeIndex].text = text
    }

    func setOCRRange(_ text: String, for id: UUID) {
        guard !isBusy, ledger == nil, operation == .ocr,
              let index = inputs.firstIndex(where: { $0.id == id }) else { return }
        inputs[index].ocrRange = text
    }

    func setConversionRange(_ text: String, for id: UUID) {
        guard !isBusy, ledger == nil, operation == .convert,
              let index = inputs.firstIndex(where: { $0.id == id }) else { return }
        inputs[index].conversionRange = text
    }

    func checkOCRLanguages(in window: ReaderWindowState) async {
        guard !isBusy, ledger == nil, operation == .ocr, window.canUseBatchPanels,
              let source = inputs.first?.source, let service = window.application.service,
              window.application.beginCommand() else { return }
        choosing = true
        checkingOCRLanguages = true
        error = nil
        defer {
            checkingOCRLanguages = false
            choosing = false
            window.application.admission.end()
        }
        ocrCapabilities = nil
        checkedOCRLanguages = false
        do {
            let capabilities = try await OCRCoordinator(reader: service).capabilities(source.sessionID, revision: source.revisionID)
            ocrCapabilities = capabilities.revisions.first { $0.revision == Self.requiredOCRRevision }
            if !runtimeOCRLanguages.contains(ocrLanguage) {
                ocrLanguage = runtimeOCRLanguages.contains("en-US") ? "en-US" : (runtimeOCRLanguages.first ?? "")
            }
            checkedOCRLanguages = true
        } catch {
            if (error as? OperationError)?.code == .providerUnavailable {
                checkedOCRLanguages = true
                window.application.recordFailure(error)
            } else {
                report(error, in: window)
            }
        }
    }

    func addCreateFiles(in window: ReaderWindowState) async {
        guard !isBusy, !hasResults, createInputs.count < inputLimit, window.canUseBatchPanels,
              let native = window.nativeWindow, let service = window.application.service,
              window.application.beginCommand() else { return }
        choosing = true
        error = nil
        defer { window.application.admission.end(); choosing = false }
        let urls = await PDFCreationViewModel.openPanel(in: native, types: PDFCreationViewModel.inputTypes,
            multiple: true, title: "Add Files to Batch Create")
        guard urls.count <= inputLimit - createInputs.count else {
            error = "Batch Create supports up to \(inputLimit) inputs."
            return
        }
        for url in urls {
            let name = url.lastPathComponent
            guard let format = PDFCreationViewModel.format(for: url), ConversionRegistry.inputs.contains(format) else {
                error = "\(name) is not a supported Create input."
                continue
            }
            guard !createInputs.contains(where: { $0.name == name }) else {
                error = "An input named \(name) is already listed."
                continue
            }
            let selection = FileAccessSelection(id: UUID(), selectedURL: url, role: .sourceRead)
            var item = PDFCreationViewModel.Item(name: name, format: format, selection: selection)
            if format == .pdf {
                do { item.pdf = try await service.pdfCreation.inspectPDF(selection) }
                catch {
                    window.application.recordFailure(error)
                    self.error = "\(name): " + PDFCreationViewModel.message(for: error)
                    if window.application.requiresRecovery { break }
                    continue
                }
            }
            createInputs.append(.init(name: name, item: item))
        }
    }

    func addCreateBlank() {
        guard !isBusy, !hasResults, createInputs.count < inputLimit else { return }
        let number = (1...inputLimit).first { number in
            !createInputs.contains { $0.name == "Blank page \(number)" }
        }
        if let number { createInputs.append(.init(name: "Blank page \(number)")) }
    }

    func updateCreateInput(_ id: UUID, _ change: (inout CreateInput) -> Void) {
        guard !isBusy, let index = createInputs.firstIndex(where: { $0.id == id }) else { return }
        change(&createInputs[index])
    }

    func moveCreateInput(_ id: UUID, by offset: Int) {
        guard !isBusy, let index = createInputs.firstIndex(where: { $0.id == id }),
              createInputs.indices.contains(index + offset) else { return }
        createInputs.swapAt(index, index + offset)
    }

    func removeCreateInput(_ id: UUID) {
        guard !isBusy else { return }
        createInputs.removeAll { $0.id == id }
    }

    func addCreateImage(to input: CreateInput, in window: ReaderWindowState) async {
        guard !isBusy, window.canUseBatchPanels, let native = window.nativeWindow,
              window.application.beginCommand() else { return }
        choosing = true
        let urls = await PDFCreationViewModel.openPanel(in: native, types: [.png, .jpeg], multiple: false,
            title: "Choose an Image Referenced by \(input.name)")
        window.application.admission.end()
        choosing = false
        guard let url = urls.first else { return }
        updateCreateInput(input.id) { row in
            row.item?.images.append(.init(identifier: url.lastPathComponent,
                selection: .init(id: UUID(), selectedURL: url, role: .sourceRead), name: url.lastPathComponent))
        }
    }

    func chooseCreateOutput(for input: CreateInput, in window: ReaderWindowState) async {
        guard !isBusy, !hasResults else { return }
        choosing = true
        error = nil
        let name = input.destination?.selectedOutputURL?.lastPathComponent
            ?? (input.name as NSString).deletingPathExtension + " Created.pdf"
        let output = await window.chooseBatchOutput(name: name)
        choosing = false
        guard let output, let url = output.selectedOutputURL else { return }
        do {
            try BatchValueAdmission.outputName(url.lastPathComponent)
            guard url.pathExtension.lowercased() == "pdf" else { throw OperationError(code: .unsupportedFormat) }
            guard !createInputs.contains(where: {
                $0.id != input.id && $0.destination?.selectedOutputURL?.standardizedFileURL == url.standardizedFileURL
            }) else {
                error = "Choose a different filename for each new PDF."
                return
            }
            updateCreateInput(input.id) { $0.destination = output }
        } catch { report(error, in: window) }
    }

    private func startCreate(in window: ReaderWindowState) {
        do {
            let rows = try createInputs.map { input in
                guard let destination = input.destination else { throw OperationError(code: .permissionDenied) }
                return BatchCoordinator.CreateRow(inputID: input.id, input: try input.intent(), destination: destination)
            }
            let job = try BatchCoordinator.CreateJob(rows: rows)
            let coordinator = try BatchCoordinator(application: window.application)
            submit(in: window) {
                let results = try await coordinator.submitCreate(job) { row, review in
                    guard !self.cancelling,
                          let input = self.createInputs.first(where: { $0.id == row.inputID }),
                          let url = row.destination.selectedOutputURL else { return false }
                    self.activeInputID = row.inputID
                    defer { self.activeInputID = nil }
                    let reports = review.candidate.fidelity.joined().filter { $0.state != .observed }
                        .map { "\($0.property) \($0.state.rawValue) — \($0.reason)" }
                    return await self.fidelityReview.confirm([
                        "Input: \(input.name)", "Pages: \(review.candidate.pageCounts.reduce(0, +))",
                        "New Copy: \(url.path)", "This copy has not been saved yet."
                    ] + reports)
                }
                self.createResults = results
                return Self.summarizeCreate(results)
            }
        } catch { report(error, in: window) }
    }

    private static func summarizeCreate(_ results: [FileResult]) -> BatchLedger.Aggregate {
        var completed = 0
        for result in results {
            switch result.outcome {
            case .completed: completed += 1
            case .cancelled, .skipped(.cancelled, .notStarted): return .cancelled
            default: break
            }
        }
        if completed == results.count { return .success }
        return completed > 0 || results.contains { !$0.committedOutputs.isEmpty } ? .partial : .failure
    }

    func addInput(in window: ReaderWindowState) async {
        guard !isBusy, ledger == nil, inputs.count < inputLimit,
              operation != .split || splitRangeCount < ReaderApplicationState.maximumBatchDestinationIDs else { return }
        choosing = true
        error = nil
        defer { choosing = false }
        do {
            guard let input = try await window.chooseBatchInput() else { return }
            guard !inputs.contains(where: { $0.source.sessionID == input.source.sessionID }) else {
                error = "That PDF is already in this batch."
                return
            }
            if operation.usesPageTarget, input.source.sessionID == insertTarget?.source.sessionID {
                error = "Choose a source PDF other than the target."
                return
            }
            inputs.append(input)
        } catch { report(error, in: window) }
    }

    func chooseOutput(for input: Input? = nil, rangeID: UUID? = nil, moveTarget: Bool = false,
                      in window: ReaderWindowState) async {
        guard !isBusy, ledger == nil, window.canUseBatchPanels else { return }
        guard !moveTarget || (operation == .move && input != nil && rangeID == nil) else { return }
        let name: String
        if let input {
            guard let current = inputs.first(where: { $0.id == input.id }) else { return }
            if operation == .split {
                guard let rangeID,
                      let index = current.splitRanges.firstIndex(where: { $0.id == rangeID }) else { return }
                let stem = (input.name as NSString).deletingPathExtension
                let suggested = index == 0 ? stem + " split.pdf" : stem + " split \(index + 1).pdf"
                name = current.splitRanges[index].destination?.selectedOutputURL?.lastPathComponent ?? suggested
            } else {
                guard [.compress, .ocr, .convert, .presentation, .removePresentation, .insert, .move, .encrypt].contains(operation),
                      rangeID == nil else { return }
                if operation == .removePresentation, current.removal.selected == nil { return }
                let stem = (input.name as NSString).deletingPathExtension
                let suggested = switch operation {
                case .ocr: stem + " OCR.pdf"
                case .convert: stem + "." + conversionControls.fileExtension
                case .presentation: stem + " Presentation.pdf"
                case .removePresentation: stem + " Presentation Removed.pdf"
                case .encrypt: stem + " Protected.pdf"
                case .insert: stem + " Insert.pdf"
                case .move: stem + (moveTarget ? " Updated Target.pdf" : " Remaining Source.pdf")
                default: input.name
                }
                let selection = moveTarget ? current.moveTargetOutput : current.destination
                name = selection?.selectedOutputURL?.lastPathComponent ?? suggested
            }
        } else {
            guard operation == .merge else { return }
            name = mergeName
        }
        choosing = true
        error = nil
        defer { choosing = false }
        let output: FileAccessSelection?
        if operation == .convert {
            guard let native = window.nativeWindow, window.application.beginCommand() else { return }
            defer { window.application.admission.end() }
            let suffix = conversionControls.fileExtension
            output = await ReaderPanels.save(in: native, title: name,
                contentTypes: [UTType(filenameExtension: suffix) ?? .data], outputName: name,
                report: { self.error = $0 })
        } else {
            output = await window.chooseBatchOutput(name: name)
        }
        guard let output, let url = output.selectedOutputURL else { return }
        do {
            try BatchValueAdmission.outputName(url.lastPathComponent)
            let suffix = url.pathExtension.lowercased()
            if operation == .convert {
                guard suffix == conversionFormat.rawValue || suffix == conversionControls.fileExtension
                        || (conversionFormat == .tiff && suffix == "tif") else {
                    error = "Choose a filename for the selected conversion format."
                    return
                }
            } else {
                guard suffix == "pdf" else { throw OperationError(code: .unsupportedFormat) }
            }
            if let input, let index = inputs.firstIndex(where: { $0.id == input.id }) {
                if let rangeID {
                    guard operation == .split,
                          let rangeIndex = inputs[index].splitRanges.firstIndex(where: { $0.id == rangeID }) else { return }
                    inputs[index].splitRanges[rangeIndex].destination = output
                } else if moveTarget {
                    inputs[index].moveTargetOutput = output
                } else {
                    inputs[index].destination = output
                }
            } else if input == nil {
                mergeName = url.lastPathComponent
                mergeDestination = output
            }
        } catch { report(error, in: window) }
    }

    func start(in window: ReaderWindowState, protection: BatchCoordinator.Protection? = nil) {
        guard canStart, window.canUseBatchPanels else { return }
        guard (operation == .encrypt) == (protection != nil) else { return }
        if operation == .create { startCreate(in: window); return }
        do {
            let (job, selections) = try makeJob(protection: protection)
            let coordinator = try BatchCoordinator(application: window.application)
            submit(in: window) {
                let result: BatchLedger
                do {
                    result = try await coordinator.submit(job, selections: selections) { id in
                        self.activeInputID = id
                    }
                } catch {
                    await self.refreshEditedInputs(job, in: window)
                    throw error
                }
                // A page edit can commit a private revision before publication
                // fails or is cancelled. Refresh the bound reader in either case.
                if job.intent.operation == .merge, let primary = job.inputs.first {
                    await window.refreshBatchPageTarget(primary.source)
                } else if self.operation == .move || self.operation == .removePresentation {
                    await self.refreshEditedInputs(job, in: window)
                } else if let target = job.intent.operation.destination {
                    await window.refreshBatchPageTarget(target)
                }
                self.ledger = result
                return result.aggregate
            }
        } catch { report(error, in: window) }
    }

    private func refreshEditedInputs(_ job: BatchJob, in window: ReaderWindowState) async {
        switch job.intent.operation {
        case .move(_, let target, _):
            await window.refreshBatchPageTarget(target)
        case .removeWatermark, .removeBackground, .removeHeader, .removeFooter, .removeBates:
            break
        default: return
        }
        for input in job.inputs {
            await window.refreshBatchPageTarget(input.source)
        }
    }

    func continueRow(_ result: FileResult, name: String, in window: ReaderWindowState) async {
        guard !isBusy, window.canUseBatchPanels,
              window.application.batchContinuationIntent(jobID: result.jobID, inputID: result.inputID) != nil
        else { return }
        choosing = true
        error = nil
        defer { choosing = false }
        let stem = (name as NSString).deletingPathExtension
        guard let destination = await window.chooseBatchOutput(name: stem + " copy.pdf") else { return }
        do {
            let coordinator = try BatchCoordinator(application: window.application)
            submit(in: window, announcement: "Batch follow-up result: ") {
                let successor = try await coordinator.continueBatch(
                    jobID: result.jobID, inputID: result.inputID, newJobID: UUID(), newInputID: UUID(),
                    idempotencyKey: UUID(), destination: destination)
                self.followUps.append(.init(name: name, ledger: successor))
                return successor.aggregate
            }
        } catch { report(error, in: window) }
    }

    private func submit(in window: ReaderWindowState, announcement: String = "Batch result: ",
                        operation: @escaping @MainActor () async throws -> BatchLedger.Aggregate) {
        error = nil
        running = true
        submission = Task {
            defer {
                submission = nil
                running = false
                cancelling = false
            }
            do {
                let result = try await operation()
                window.active?.announce(announcement + Self.summary(result))
            } catch {
                report(error, in: window)
                submissionFailed = !hasResults
            }
        }
    }

    func cancel() {
        guard running, !cancelling else { return }
        cancelling = true
        submission?.cancel()
        if operation == .ocr || operation == .convert || operation == .create { fidelityReview.cancel() }
        if let review = compressionReview { resolveCompression(review.inputID, accepted: false) }
    }

    func resolveCompression(_ inputID: UUID, accepted: Bool) {
        guard compressionReview?.inputID == inputID, let decision = compressionDecision else { return }
        compressionDecision = nil
        compressionReview = nil
        decision.resume(returning: accepted && !cancelling)
    }

    private func reviewCompression(_ input: Input, destination: URL, preview: CompressionPreview) async -> Bool {
        guard running, !cancelling, !Task.isCancelled, compressionDecision == nil,
              case .lossy(let settings) = preview.request.settings, let image = preview.image else { return false }
        return await withCheckedContinuation { decision in
            compressionDecision = decision
            compressionReview = .init(inputID: input.id, inputName: input.name, destination: destination,
                                      preview: preview, settings: settings, image: image)
        }
    }

    private func makeJob(protection: BatchCoordinator.Protection?) throws -> (BatchJob, BatchCoordinator.Selections) {
        var selections = BatchCoordinator.Selections(mergeOutput: mergeDestination)
        let conversionOptions = operation == .convert ? try conversionControls.options() : nil
        let presentationCommand = operation == .presentation ? try presentation.command() : nil
        let removalID = operation == .removePresentation ? UUID() : nil
        let rows = try inputs.enumerated().map { index, input in
            let outputs: [FileAccessSelection]
            let pageSelection: BatchPageSelection?
            switch operation {
            case .create: throw OperationError(code: .unsupportedContent)
            case .merge:
                outputs = [mergeDestination].compactMap { $0 }
                pageSelection = nil
            case .split:
                outputs = try input.splitRanges.map { range in
                    guard let destination = range.destination else { throw OperationError(code: .permissionDenied) }
                    return destination
                }
                pageSelection = try input.splitSelection()
            case .insert:
                outputs = [input.destination].compactMap { $0 }
                pageSelection = try input.insertSelection()
            case .move:
                guard let sourceOutput = input.destination, let targetOutput = input.moveTargetOutput else {
                    throw OperationError(code: .permissionDenied)
                }
                outputs = [sourceOutput, targetOutput]
                pageSelection = try input.insertSelection(isMove: true)
            case .compress, .ocr, .encrypt:
                outputs = [input.destination].compactMap { $0 }
                pageSelection = operation == .ocr ? try input.ocrSelection() : nil
            case .convert:
                guard let conversionOptions else { throw OperationError(code: .unsupportedFormat) }
                outputs = [input.destination].compactMap { $0 }
                pageSelection = try input.conversionSelection(limit: conversionPageLimit)
                selections.conversionOptions[input.id] = conversionOptions
            case .presentation:
                guard let presentationCommand else { throw OperationError(code: .unsupportedContent) }
                outputs = [input.destination].compactMap { $0 }
                // Presentation pages travel in the native adjunct. BatchRequest
                // admits no wire-level page selection for these commands.
                pageSelection = nil
                selections.presentationAdditions[input.id] = try presentation.spec(
                    pages: input.presentationPages(), command: presentationCommand)
            case .removePresentation:
                guard let removalID, let removalKind else { throw OperationError(code: .unsupportedContent) }
                outputs = [input.destination].compactMap { $0 }
                pageSelection = nil
                selections.presentationRemovals[input.id] = try input.removal.element(
                    id: removalID, kind: removalKind, source: input.source)
            }
            guard let url = outputs.first?.selectedOutputURL else { throw OperationError(code: .permissionDenied) }
            if operation != .merge { selections.outputs[input.id] = outputs }
            return try JobInput(inputID: input.id, sequence: index + 1, source: input.source,
                outputName: url.lastPathComponent, selection: pageSelection)
        }
        let command: BatchOperation
        switch operation {
        case .create: throw OperationError(code: .unsupportedContent)
        case .merge: command = .merge
        case .split: command = .split(ranges: nil)
        case .insert, .move:
            guard let insertTarget, let insertOffset else { throw OperationError(code: .unsupportedContent) }
            command = operation == .move
                ? .move(destination: insertTarget.source, at: insertOffset)
                : .insert(destination: insertTarget.source, at: insertOffset)
        case .compress:
            guard let configured = compressionSettings else { throw OperationError(code: .unsupportedContent) }
            command = .compress(configured)
        case .encrypt:
            guard let protection else { throw OperationError(code: .passwordRequired) }
            command = .encrypt(requireOpeningPassword: true, canPrint: protection.restrictions.canPrint)
            for row in rows {
                selections.protection[row.inputID] = protection
            }
        case .ocr:
            guard canRunOCR else { throw OperationError(code: .providerUnqualified) }
            command = .ocr(mode: ocrMode, languages: [ocrLanguage])
            selections.reviewOCR = { [weak self] lines in
                guard let self, self.running, !self.cancelling else { return false }
                return await self.fidelityReview.confirm(lines)
            }
        case .convert:
            command = .convert(format: conversionFormat)
            selections.reviewSingleConversion = { [weak self] row, destination, disclosure in
                guard let self, self.running, !self.cancelling,
                      let input = self.inputs.first(where: { $0.id == row.inputID }),
                      let url = destination.selectedOutputURL else { return false }
                let range = input.conversionRange.trimmingCharacters(in: .whitespacesAndNewlines)
                let reports = disclosure.fidelity.map { "\($0.property): \($0.reason)" }
                return await self.fidelityReview.confirm([
                    "Input: \(input.name)", range.isEmpty ? "All pages" : "Pages: \(range)", "New Copy: \(url.path)"
                ] + reports)
            }
        case .presentation:
            guard let presentationCommand else { throw OperationError(code: .unsupportedContent) }
            command = presentationCommand
        case .removePresentation:
            guard let removalID, let removalKind else { throw OperationError(code: .unsupportedContent) }
            switch removalKind {
            case .watermark: command = .removeWatermark(elementID: removalID)
            case .background: command = .removeBackground(elementID: removalID)
            case .header: command = .removeHeader(elementID: removalID)
            case .footer: command = .removeFooter(elementID: removalID)
            case .bates: command = .removeBates(elementID: removalID)
            case .pageNumber: throw OperationError(code: .unsupportedContent)
            }
        }
        if case .compress(.lossy) = command {
            let selectedInputs = inputs
            selections.confirmLossyCompression = { [weak self] row, preview in
                guard let self, let input = selectedInputs.first(where: { $0.id == row.inputID }),
                      let destination = input.destination?.selectedOutputURL else { return false }
                return await self.reviewCompression(input, destination: destination, preview: preview)
            }
        }
        let intent = try BatchRequest(inputs: rows, operation: command)
        guard let primary = intent.sourceBindings.first else { throw OperationError(code: .unsupportedContent) }
        let additional = Array(intent.sourceBindings.dropFirst())
        let request = OperationRequest(operationID: UUID(), sessionID: primary.sessionID,
            expectedRevisionID: primary.revisionID, command: .batch(intent), idempotencyKey: UUID(),
            additionalSources: additional)
        return (try BatchJob(request: request, createdAt: Date()), selections)
    }

    private func report(_ failure: any Error, in window: ReaderWindowState) {
        window.application.recordFailure(failure)
        let message = Self.reason(BatchCoordinator.failure(failure))
        error = message
        window.active?.announce(message)
    }

    static func summary(_ aggregate: BatchLedger.Aggregate) -> String {
        switch aggregate {
        case .success: "Completed"
        case .partial: "Partial"
        case .failure: "Failed"
        case .cancelled: "Cancelled"
        }
    }

    static func reason(_ code: OperationErrorCode) -> String {
        switch code {
        case .invalidPDF: "Invalid PDF"
        case .nameCollision: "Destination already exists"
        case .revisionConflict: "The document changed. Select it again to use the current revision."
        case .diskFull: "The disk is full."
        case .unsupportedFormat: "Choose a PDF filename."
        case .unsupportedContent: "This PDF or selection is outside the supported profile."
        case .fidelityRequiresReview: "Fidelity review was not accepted."
        default: ReaderWindowState.message(for: OperationError(code: code))
        }
    }
}
