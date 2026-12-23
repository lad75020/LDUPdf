import CoreGraphics
import Foundation
import SwiftUI

@MainActor struct BatchView: View {
    @Bindable var model: BatchViewModel
    let window: ReaderWindowState
    @FocusState private var operationFocused: Bool
    @State private var openingPassword = ""
    @State private var ownerPassword = ""
    @State private var allowsPrinting = false
    @State private var allowsCopying = false

    private var canConfigure: Bool {
        !model.isBusy && !window.application.isBusy && !window.application.requiresRecovery
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Batch").font(.title2).accessibilityAddTraits(.isHeader)
                    if let ledger = model.ledger {
                        results(ledger)
                        if !model.followUps.isEmpty {
                            followUpResults
                        }
                    } else if let results = model.createResults, let aggregate = model.createAggregate {
                        resultList(results, aggregate: aggregate, copyCount: results.flatMap(\.committedOutputs).count) { id in
                            model.createInputs.first { $0.id == id }?.name
                        }
                    } else if let review = model.compressionReview {
                        compressionReview(review)
                    } else if !model.submissionFailed {
                        draft.disabled(!canConfigure)
                    }
                    if let error = model.error {
                        status(error, id: "batch.error")
                    }
                }
                .frame(maxWidth: 720, alignment: .leading)
                .padding(24)
                .frame(maxWidth: .infinity)
            }
            Divider()
            footer
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("batch.panel")
        .defaultFocus($operationFocused, true)
        .modifier(T101DisclosureSheet(operation: model.fidelityReview,
                                      title: reviewTitle, accept: reviewAction))
        .onChange(of: model.operation) {
            clearPasswords()
            allowsPrinting = false
            allowsCopying = false
        }
        .onDisappear {
            clearPasswords()
            if model.operation == .ocr || model.operation == .convert || model.operation == .create
                || (model.operation == .compress && model.compressionPreset == .lossy) {
                model.cancel()
            }
        }
    }

    private var reviewTitle: String {
        switch model.operation {
        case .create: "Review Batch Create Copy"
        case .convert: "Review Batch Conversion Fidelity"
        default: "Review Batch OCR Changes"
        }
    }

    private var reviewAction: String {
        switch model.operation {
        case .create: "Save Created Copy"
        case .convert: "Save Converted Copy"
        default: "Accept and Run OCR"
        }
    }

    private var draft: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("Batch Operation", selection: $model.operation) {
                ForEach(BatchViewModel.Operation.allCases) { operation in
                    Text(operation.rawValue).tag(operation)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("batch.operation")
            .focused($operationFocused)

            if model.operation == .create {
                createDraft
            } else {
                pdfDraft
            }
        }
    }

    @ViewBuilder private var pdfDraft: some View {
        switch model.operation {
        case .create: EmptyView()
        case .merge:
            Text("Pages are merged in the order shown. The merged pages become the first PDF’s working copy in the reader.")
                .foregroundStyle(.secondary)
        case .split:
            Text("Enter pages such as 2-4. Split saves one new copy per range, in the order shown.")
                .foregroundStyle(.secondary)
        case .compress:
            compressionConfiguration
        case .encrypt:
            encryptionConfiguration
        case .ocr:
            ocrConfiguration
        case .convert:
            conversionConfiguration
        case .presentation:
            presentationConfiguration
        case .removePresentation:
            Picker("Presentation Kind", selection: $model.removalKind) {
                Text("Choose Kind").tag(nil as PresentationKindValue?)
                ForEach(BatchViewModel.PresentationSettings.kinds, id: \.self) { kind in
                    Text(kind == .bates ? "Bates Numbering" : kind.rawValue.capitalized).tag(Optional(kind))
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("batch.removal.kind")
            Text("Enter a page and PDF coordinates in points from the lower left. Inspect and choose one imported occurrence in each PDF.")
                .foregroundStyle(.secondary)
        case .insert, .move:
            insertConfiguration
        }

        HStack {
            Text("Input Order").font(.headline).accessibilityAddTraits(.isHeader)
            Spacer()
            Button("Add Files…") { Task { await model.addInput(in: window) } }
                .disabled(model.inputs.count >= model.inputLimit)
        }
        if model.inputs.isEmpty {
            Text(model.operation == .merge ? "Select at least two PDFs to merge." : "Select PDFs to include.")
                .foregroundStyle(.secondary)
        }
        if model.inputs.count > model.inputLimit {
            Text("Merge supports up to \(model.inputLimit) PDFs. Remove inputs to continue.")
        }
        VStack(alignment: .leading, spacing: 10) {
            ForEach(model.inputs) { input in
                inputRow(input)
                Divider()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("batch.inputs")

        if model.operation == .merge {
            TextField("Output Name", text: $model.mergeName)
            Button("Choose Destination…") { Task { await model.chooseOutput(in: window) } }
            destinationPreview(model.mergeDestination)
        }
    }

    private var validPasswords: Bool {
        (1...32).contains(openingPassword.utf8.count) && (1...32).contains(ownerPassword.utf8.count)
            && !openingPassword.utf8.elementsEqual(ownerPassword.utf8)
            && !openingPassword.utf8.contains(0) && !ownerPassword.utf8.contains(0)
    }

    private var encryptionConfiguration: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Apply the same protection to every selected copy. Original PDFs stay unchanged.")
                .foregroundStyle(.secondary)
            SecureField("Opening password", text: $openingPassword)
                .accessibilityIdentifier("batch.encrypt.openingPassword")
            SecureField("Owner password", text: $ownerPassword)
                .accessibilityIdentifier("batch.encrypt.ownerPassword")
            Text("Use two distinct passwords of 1–32 UTF-8 bytes.")
                .foregroundStyle(.secondary)
            Toggle("Allow printing with the opening password", isOn: $allowsPrinting)
                .toggleStyle(.checkbox)
                .accessibilityIdentifier("batch.encrypt.printing")
            Toggle("Allow copying with the opening password", isOn: $allowsCopying)
                .toggleStyle(.checkbox)
            Text("Editing, commenting, filling forms, and signing are restricted. This protection profile can use legacy encryption.")
                .foregroundStyle(.secondary)
        }
    }

    private func startBatch() {
        guard model.operation == .encrypt else {
            model.start(in: window)
            return
        }
        guard validPasswords,
              let user = try? EphemeralPDFCredential(password: openingPassword),
              let owner = try? EphemeralPDFCredential(password: ownerPassword) else { return }
        clearPasswords()
        let restrictions = ProtectionUsageRestrictions(canCopy: allowsCopying, canEdit: false, canAnnotate: false,
                                                        canFill: false, canSign: false, canPrint: allowsPrinting)
        model.start(in: window, protection: .init(user: user, owner: owner, restrictions: restrictions))
    }

    private func clearPasswords() {
        openingPassword = ""
        ownerPassword = ""
    }

    private var createDraft: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Create saves one new PDF per input, in the order shown.")
                .foregroundStyle(.secondary)
            HStack {
                Text("Input Order").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Add Files…") { Task { await model.addCreateFiles(in: window) } }
                Button("Add Blank Page") { model.addCreateBlank() }
            }
            .disabled(model.createInputs.count >= model.inputLimit)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(model.createInputs) { input in
                    createRow(input)
                    Divider()
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("batch.inputs")
        }
    }

    private func createRow(_ input: BatchViewModel.CreateInput) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if let index = model.createInputs.firstIndex(where: { $0.id == input.id }) {
                    Text("\(index + 1).").foregroundStyle(.secondary).accessibilityHidden(true)
                }
                Text(input.name).accessibilityIdentifier("batch.input." + input.name)
                Spacer()
                Button { model.moveCreateInput(input.id, by: -1) } label: { Image(systemName: "arrow.up") }
                    .accessibilityLabel("Move \(input.name) earlier")
                    .disabled(model.createInputs.first?.id == input.id)
                Button { model.moveCreateInput(input.id, by: 1) } label: { Image(systemName: "arrow.down") }
                    .accessibilityLabel("Move \(input.name) later")
                    .disabled(model.createInputs.last?.id == input.id)
                Button { model.removeCreateInput(input.id) } label: { Image(systemName: "minus.circle") }
                    .accessibilityLabel("Remove \(input.name) from batch")
            }
            if let item = input.item {
                Text(PDFCreationViewModel.label(item.format) + " · " + ConversionRegistry.profile(item.format))
                    .font(.caption).foregroundStyle(.secondary)
                PDFCreationItemOptions(item: item, currentItem: { currentCreateInput(input.id)?.item },
                    update: { change in
                        model.updateCreateInput(input.id) { row in
                            if var item = row.item {
                                change(&item)
                                row.item = item
                            }
                        }
                    }, addImage: { Task { await model.addCreateImage(to: input, in: window) } })
            } else {
                TextField("Page Width (pt)", text: createDimension(input.id, \.width))
                TextField("Page Height (pt)", text: createDimension(input.id, \.height))
            }
            if let issue = createIssue(input) {
                Text(issue).foregroundStyle(.secondary)
            }
            Button("Choose Destination…") { Task { await model.chooseCreateOutput(for: input, in: window) } }
                .accessibilityLabel("Choose Destination for \(input.name)")
                .accessibilityIdentifier("batch.destination." + input.name)
            destinationPreview(input.destination, pathID: "batch.destinationPath." + input.name)
        }
    }

    private func currentCreateInput(_ id: UUID) -> BatchViewModel.CreateInput? {
        model.createInputs.first { $0.id == id }
    }

    private func createDimension(_ id: UUID, _ path: WritableKeyPath<BatchViewModel.CreateInput, String>) -> Binding<String> {
        Binding(get: { currentCreateInput(id)?[keyPath: path] ?? "" },
                set: { value in model.updateCreateInput(id) { $0[keyPath: path] = value } })
    }

    private func createIssue(_ input: BatchViewModel.CreateInput) -> String? {
        do { _ = try input.intent(); return nil }
        catch { return PDFCreationViewModel.message(for: error) }
    }

    private var compressionConfiguration: some View {
        Group {
            Picker("Compression Preset", selection: $model.compressionPreset) {
                ForEach(BatchViewModel.CompressionPreset.allCases, id: \.self) { preset in
                    Text(preset.rawValue).tag(preset)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("batch.compression.preset")
            if model.compressionPreset == .lossy {
                TextField("Image Quality (%)", text: $model.imageQuality)
                TextField("Maximum Image DPI", text: $model.maximumImageDPI)
                if model.compressionSettings == nil {
                    Text("Enter a whole-number quality from 0 to 100 and a maximum DPI from 36 to 2400.")
                        .foregroundStyle(.secondary)
                }
                Text("Lossy compression supports certain single-page PDFs with one full-page image. Review each measured result before saving its copy.")
                    .foregroundStyle(.secondary)
            } else {
                Text("Lossless compression can produce a smaller, unchanged, or larger file.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var insertConfiguration: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let candidate = model.currentInsertTarget(in: window) {
                Button("Use Current Reader as Target") { model.bindInsertTarget(candidate) }
                    .disabled(candidate == model.insertTarget)
            }
            if let target = model.insertTarget {
                LabeledContent("Target PDF") { status(target.name, id: "batch.insert.target") }
                TextField("Insert After Page", text: $model.insertPosition, prompt: Text("0 for beginning"))
                    .accessibilityIdentifier("batch.insert.position")
                Text("Enter 0–\(target.maximumOffset). Each later row uses the same position in the previous row’s target revision.")
                    .foregroundStyle(.secondary)
            } else {
                Text("Select the target from its reader before starting \(model.operation.rawValue).")
                    .foregroundStyle(.secondary)
            }
            if model.operation == .move {
                status("Move commits the source and target edits together as private working revisions. After that, each new copy can save independently. The original files stay unchanged.",
                       id: "batch.move.disclosure")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var presentationConfiguration: some View {
        Group {
            Picker("Presentation Kind", selection: $model.presentation.kind) {
                ForEach(BatchViewModel.PresentationSettings.kinds, id: \.self) { kind in
                    Text(kind == .bates ? "Bates Numbering" : kind.rawValue.capitalized).tag(kind)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("batch.presentation.kind")

            if model.presentation.kind == .background {
                HStack {
                    presentationField("Red", text: $model.presentation.red)
                    presentationField("Green", text: $model.presentation.green)
                    presentationField("Blue", text: $model.presentation.blue)
                }
                Text("Opaque background fills the page crop box. Enter RGB values from 0 to 1.")
                    .foregroundStyle(.secondary)
            } else {
                if model.presentation.kind == .bates {
                    presentationField("Bates Prefix", text: $model.presentation.prefix)
                    HStack {
                        presentationField("Start Number", text: $model.presentation.start)
                        presentationField("Minimum Digits", text: $model.presentation.digits)
                    }
                    Text("Use an optional printable ASCII prefix and 1–12 digits. The start number must fit. Numbering starts again in each PDF.")
                        .foregroundStyle(.secondary)
                } else {
                    TextField("Presentation Text", text: $model.presentation.text)
                    Text("Enter one line of printable ASCII text.")
                        .foregroundStyle(.secondary)
                }
                Text(presentationPlacement)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func presentationField(_ title: String, text: Binding<String>) -> some View {
        LabeledContent(title) {
            TextField(title, text: text)
                .labelsHidden()
                .accessibilityLabel(title)
        }
    }

    private var presentationPlacement: String {
        switch model.presentation.kind {
        case .header: "Black 12 pt Helvetica, top left."
        case .footer, .bates: "Black 12 pt Helvetica, bottom left."
        default: "Black 12 pt Helvetica, halfway down the left side."
        }
    }

    private var conversionConfiguration: some View {
        Group {
            Picker("Conversion Format", selection: $model.conversionFormat) {
                ForEach(BatchViewModel.conversionFormats, id: \.self) { format in
                    Text(ExportControls.label(format)).tag(format)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("batch.convert.format")
            if model.conversionControls.raster {
                Text(model.conversionPageLimit == 1
                     ? "Select one page per PDF. Images use 144 DPI."
                     : "Selected pages are saved in one TIFF at 144 DPI.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var ocrConfiguration: some View {
        Group {
            Picker("OCR Mode", selection: $model.ocrMode) {
                Text("Searchable").tag(OCRMode.searchable)
                Text("Editable").tag(OCRMode.editable)
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("batch.ocr.mode")
            Picker("Recognition Language", selection: $model.ocrLanguage) {
                if model.runtimeOCRLanguages.isEmpty { Text("None available").tag("") }
                ForEach(model.runtimeOCRLanguages, id: \.self) { tag in
                    Text(OCRViewModel.languageName(tag)).tag(tag)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("batch.ocr.language")
            .disabled(model.runtimeOCRLanguages.isEmpty)
            if model.checkingOCRLanguages {
                ProgressView("Checking OCR languages…")
            } else {
                Button("Check OCR Languages") { Task { await model.checkOCRLanguages(in: window) } }
                    .disabled(model.inputs.isEmpty)
            }
            if let message = model.ocrLanguageStatus {
                status(message, id: "batch.ocr.languageStatus").foregroundStyle(.secondary)
            }
        }
    }

    private func compressionReview(_ review: BatchViewModel.CompressionReview) -> some View {
        let preview = review.preview
        let image = review.image
        let quality = Int((review.settings.imageQuality * 100).rounded())
        return VStack(alignment: .leading, spacing: 10) {
            Text("Review Lossy Compression").font(.headline).accessibilityAddTraits(.isHeader)
            LabeledContent("Input") { status(review.inputName, id: "batch.compression.input") }
            LabeledContent("New Copy", value: review.destination.path)
            LabeledContent("Settings", value: "\(quality)%, \(review.settings.maximumImageDPI) DPI maximum")
            LabeledContent("Original Bytes") { status(String(preview.sourceBytes), id: "batch.compression.originalBytes") }
            LabeledContent("Candidate Bytes") { status(String(preview.candidateBytes), id: "batch.compression.candidateBytes") }
            LabeledContent("Size Change", value: preview.sizeChange.rawValue.capitalized)
            Text("Image resampling may reduce quality.")
            HStack(alignment: .top, spacing: 16) {
                compressionSample("Original image sample", size: image.sourceSize, thumbnail: image.source,
                                  channels: image.channels)
                compressionSample("Candidate image sample", size: image.candidateSize, thumbnail: image.candidate,
                                  channels: image.channels)
            }
            LabeledContent("Changed Channel Samples", value: image.changedSampleCount.formatted())
            LabeledContent("Mean Absolute Sample Error", value: image.meanAbsoluteSampleError.formatted())
            LabeledContent("Maximum Absolute Sample Error", value: image.maximumAbsoluteSampleError.formatted())
            Text("Sample errors measure differences on an 8-bit scale from 0 to 255.")
                .foregroundStyle(.secondary)
            HStack {
                Button("Decline Copy") { model.resolveCompression(review.inputID, accepted: false) }
                Button("Save Compressed Copy") { model.resolveCompression(review.inputID, accepted: true) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("batch.compression.review")
    }

    private func compressionSample(_ label: String, size: CompressionPreview.PixelSize,
                                   thumbnail: CompressionPreview.Thumbnail, channels: Int) -> some View {
        let colorSpace = channels == 1 ? CGColorSpaceCreateDeviceGray() : CGColorSpaceCreateDeviceRGB()
        let width = thumbnail.size.width
        let height = thumbnail.size.height
        return VStack(alignment: .leading, spacing: 4) {
            Text(label)
            Text("\(size.width) × \(size.height) pixels").foregroundStyle(.secondary)
            if let provider = CGDataProvider(data: thumbnail.samples as CFData),
               let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: channels * 8,
                                   bytesPerRow: width * channels, space: colorSpace,
                                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) {
                Image(decorative: image, scale: 1)
            }
        }
    }

    private func inputRow(_ input: BatchViewModel.Input) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if let index = model.inputs.firstIndex(where: { $0.id == input.id }) {
                    Text("\(index + 1).").foregroundStyle(.secondary).accessibilityHidden(true)
                }
                Text(input.name)
                    .accessibilityIdentifier("batch.input." + input.name)
                Spacer()
                Button { model.move(input.id, by: -1) } label: { Image(systemName: "arrow.up") }
                    .accessibilityLabel("Move \(input.name) earlier")
                    .help("Move earlier")
                    .disabled(model.inputs.first?.id == input.id)
                Button { model.move(input.id, by: 1) } label: { Image(systemName: "arrow.down") }
                    .accessibilityLabel("Move \(input.name) later")
                    .help("Move later")
                    .disabled(model.inputs.last?.id == input.id)
                Button { model.remove(input.id) } label: { Image(systemName: "minus.circle") }
                    .accessibilityLabel("Remove \(input.name) from batch")
                    .help("Remove from batch")
            }
            if model.operation == .split {
                splitConfiguration(input)
            } else if [.compress, .ocr, .convert, .presentation, .removePresentation, .insert, .move, .encrypt].contains(model.operation) {
                if model.operation == .presentation {
                    presentationPages(input)
                }
                if model.operation == .removePresentation {
                    presentationRemoval(input)
                }
                if model.operation == .ocr {
                    TextField("OCR Pages (blank for all)", text: Binding(get: { input.ocrRange },
                        set: { model.setOCRRange($0, for: input.id) }))
                        .accessibilityLabel("OCR Pages for \(input.name)")
                        .accessibilityIdentifier("batch.ocr.range." + input.name)
                    if (try? input.ocrSelection()) == nil {
                        Text("Enter up to 32 unique pages between 1 and \(input.pages.count).")
                            .foregroundStyle(.secondary)
                    }
                }
                if model.operation == .convert {
                    TextField("Conversion Pages", text: Binding(get: { input.conversionRange },
                        set: { model.setConversionRange($0, for: input.id) }),
                        prompt: Text(model.conversionPageLimit == 1 ? "e.g. 2" : "e.g. 3,1-2"))
                        .accessibilityLabel("Conversion Pages for \(input.name)")
                        .accessibilityIdentifier("batch.convert.range." + input.name)
                    if (try? input.conversionSelection(limit: model.conversionPageLimit)) == nil {
                        Text(model.conversionPageLimit == 1
                             ? "Enter one page between 1 and \(input.pages.count)."
                             : "Enter up to 100 unique pages between 1 and \(input.pages.count).")
                            .foregroundStyle(.secondary)
                    }
                }
                if model.operation.usesPageTarget {
                    TextField("Source Pages", text: Binding(get: { input.insertRange },
                        set: { model.setInsertRange($0, for: input.id) }), prompt: Text("e.g. 2,4-5"))
                        .accessibilityLabel("Source Pages for \(input.name)")
                        .accessibilityIdentifier("batch.insert.range." + input.name)
                    if (try? input.insertSelection(isMove: model.operation == .move)) == nil {
                        Text(model.operation == .move
                             ? "Enter unique pages between 1 and \(input.pages.count) and leave at least one source page."
                             : "Enter unique pages between 1 and \(input.pages.count).")
                            .foregroundStyle(.secondary)
                    }
                }
                if model.operation == .move {
                    moveDestinations(input)
                } else {
                    Button("Choose Destination…") { Task { await model.chooseOutput(for: input, in: window) } }
                        .accessibilityLabel("Choose Destination for \(input.name)")
                        .accessibilityIdentifier("batch.destination." + input.name)
                        .disabled(model.operation == .removePresentation && input.removal.selected == nil)
                    if [.ocr, .convert, .presentation, .removePresentation, .insert, .encrypt].contains(model.operation) {
                        destinationPreview(input.destination, pathID: "batch.destinationPath." + input.name)
                    } else {
                        destinationPreview(input.destination)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func presentationRemoval(_ input: BatchViewModel.Input) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                removalField("Page", field: \.page, input: input)
                removalField("X", field: \.x, input: input)
                removalField("Y", field: \.y, input: input)
                Button("Inspect at Coordinates") { Task { await model.inspectRemoval(input.id, in: window) } }
                    .accessibilityLabel("Inspect at Coordinates for \(input.name)")
                    .accessibilityIdentifier("batch.removal.inspect." + input.name)
                    .disabled(input.removal.query(pages: input.pages) == nil)
            }
            if input.removal.inspected && input.removal.hits.isEmpty {
                Text("No supported imported occurrence at these coordinates.").foregroundStyle(.secondary)
            }
            ForEach(input.removal.hits, id: \.selector.token.engineObjectLocator) { hit in
                let token = hit.selector.token
                let isSelected = input.removal.selected == hit
                Button { model.selectRemoval(hit, for: input.id) } label: {
                    Label(removalLabel(hit), systemImage: isSelected ? "checkmark.circle.fill" : "circle")
                }
                .disabled(model.removalKind == nil)
                .accessibilityValue(isSelected ? "Selected" : "Unselected")
                .accessibilityIdentifier("batch.removal.hit." + input.name + "." + token.engineObjectLocator)
            }
        }
    }

    private func removalField(_ title: String, field: WritableKeyPath<BatchViewModel.PresentationRemoval, String>,
                              input: BatchViewModel.Input) -> some View {
        TextField(title, text: Binding(get: { input.removal[keyPath: field] },
            set: { model.setRemovalQuery($0, at: field, for: input.id) }))
            .accessibilityLabel("\(title) for \(input.name)")
            .accessibilityIdentifier("batch.removal." + title.lowercased() + "." + input.name)
    }

    private func removalLabel(_ hit: ImportedPresentationSelector) -> String {
        let token = hit.selector.token
        let occurrence = token.engineObjectLocator.split(separator: ":").last.map(String.init) ?? token.engineObjectLocator
        guard let bounds = token.boundingQuads.first else { return "Select \(hit.primitive.rawValue) \(occurrence)" }
        let x = bounds.lowerLeft.x.formatted(.number.precision(.fractionLength(0...2)))
        let y = bounds.lowerLeft.y.formatted(.number.precision(.fractionLength(0...2)))
        let right = bounds.upperRight.x.formatted(.number.precision(.fractionLength(0...2)))
        let top = bounds.upperRight.y.formatted(.number.precision(.fractionLength(0...2)))
        return "Select \(hit.primitive.rawValue) \(occurrence) · (\(x), \(y))–(\(right), \(top))"
    }

    private func moveDestinations(_ input: BatchViewModel.Input) -> some View {
        Group {
            Button("Choose Remaining Source Copy…") { Task { await model.chooseOutput(for: input, in: window) } }
                .accessibilityLabel("Choose Remaining Source Copy for \(input.name)")
                .accessibilityIdentifier("batch.move.sourceOutput." + input.name)
            destinationPreview(input.destination, pathID: "batch.move.sourcePath." + input.name,
                               label: "Remaining Source Copy")
            Button("Choose Updated Target Copy…") {
                Task { await model.chooseOutput(for: input, moveTarget: true, in: window) }
            }
            .accessibilityLabel("Choose Updated Target Copy for \(input.name)")
            .accessibilityIdentifier("batch.move.targetOutput." + input.name)
            destinationPreview(input.moveTargetOutput, pathID: "batch.move.targetPath." + input.name,
                               label: "Updated Target Copy")
        }
    }

    private func presentationPages(_ input: BatchViewModel.Input) -> some View {
        Group {
            if (1...64).contains(input.pages.count) {
                let range = input.pages.count == 1 ? "1" : "1-\(input.pages.count)"
                TextField("Presentation Pages", text: Binding(get: { input.presentationRange },
                    set: { model.setPresentationRange($0, for: input.id) }), prompt: Text(range))
                    .accessibilityLabel("Presentation Pages for \(input.name)")
                    .accessibilityIdentifier("batch.presentation.range." + input.name)
                Text("Enter \(range) to include every page in order.")
                    .foregroundStyle(.secondary)
            } else {
                Text("Batch presentation requires a PDF with 1–64 pages.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func splitConfiguration(_ input: BatchViewModel.Input) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(input.splitRanges.enumerated()), id: \.element.id) { index, range in
                let number = index + 1
                let title = input.splitRanges.count == 1 ? "Page Range" : "Page Range \(number)"
                let identifier = input.name + (index == 0 ? "" : ".\(number)")
                VStack(alignment: .leading, spacing: 4) {
                    if input.splitRanges.count > 1 { Divider() }
                    HStack {
                        TextField(title, text: Binding(get: { model.range(range.id, for: input.id) },
                            set: { model.setRange($0, rangeID: range.id, for: input.id) }))
                            .accessibilityLabel("\(title) for \(input.name)")
                            .accessibilityIdentifier("batch.range." + identifier)
                        if index > 0 {
                            Button("Remove Range") { model.removeSplitRange(range.id, from: input.id) }
                                .accessibilityLabel("Remove range \(number) from \(input.name)")
                        }
                    }
                    Button("Choose Destination…") {
                        Task { await model.chooseOutput(for: input, rangeID: range.id, in: window) }
                    }
                    .accessibilityLabel(index == 0 && input.splitRanges.count == 1
                        ? "Choose Destination for \(input.name)"
                        : "Choose Destination for range \(number) of \(input.name)")
                    .accessibilityIdentifier("batch.destination." + identifier)
                    destinationPreview(range.destination, pathID: "batch.destinationPath." + identifier)
                }
            }
            if (try? input.splitSelection()) == nil {
                Text("Enter unique pages between 1 and \(input.pages.count) across all ranges, within the Split page limit.")
                    .foregroundStyle(.secondary)
            }
            if !input.splitDestinationsHaveUniqueNames {
                Text("Choose a different PDF filename for each range of this input.")
                    .foregroundStyle(.secondary)
            }
            Button("Add Range") { model.addSplitRange(to: input.id) }
                .accessibilityLabel("Add Range for \(input.name)")
                .accessibilityIdentifier("batch.addRange." + input.name)
                .disabled(!model.canAddSplitRange(to: input))
        }
    }

    private func destinationPreview(_ selection: FileAccessSelection?, pathID: String? = nil,
                                    label: String = "New Copy") -> some View {
        Group {
            if let url = selection?.selectedOutputURL {
                LabeledContent(label) {
                    Group {
                        if let pathID { status(url.path, id: pathID) }
                        else { Text(url.path) }
                    }
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("Choose a destination for the new copy.").foregroundStyle(.secondary)
            }
        }
    }

    private var footer: some View {
        HStack {
            if model.running {
                let state = if model.cancelling { "Cancelling…" }
                    else if model.compressionReview != nil || model.fidelityReview.disclosure != nil { "Awaiting fidelity review" }
                    else { "Running" }
                ProgressView().controlSize(.small).accessibilityHidden(true)
                status(state, id: "batch.state")
                if let name = model.activeInputName {
                    status("Active input: \(name)", id: "batch.activeInput")
                }
                Spacer()
                Button("Cancel Batch", action: model.cancel)
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.cancelling)
            } else {
                if window.application.requiresRecovery {
                    Button("Recover Worker") { window.recover() }
                        .accessibilityIdentifier("batch.recoverWorker")
                        .help("Recover the document worker before continuing a batch row.")
                        .disabled(model.choosing || window.application.isBusy)
                }
                Spacer()
                Button("Close Batch") { model.visible = false }
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.choosing)
                if model.hasResults || model.submissionFailed {
                    Button("New Batch", action: model.reset)
                        .disabled(!canConfigure)
                } else {
                    Button("Print Preview…") { window.showPrintPreview() }
                        .disabled(!window.canPrintBatch)
                    Button("Start Batch", action: startBatch)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.return, modifiers: [.command])
                        .disabled(!canConfigure || !model.canStart || (model.operation == .encrypt && !validPasswords))
                }
            }
        }
        .padding(12)
    }

    private func results(_ ledger: BatchLedger) -> some View {
        resultList(ledger.results, aggregate: ledger.aggregate, copyCount: ledger.committedOutputs.count) { id in
            model.inputs.first { $0.id == id }?.name
        }
    }

    private func resultList(_ results: [FileResult], aggregate: BatchLedger.Aggregate, copyCount: Int,
                            name: @escaping (UUID) -> String?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            status(BatchViewModel.summary(aggregate), id: "batch.summary").font(.headline)
            VStack(alignment: .leading, spacing: 10) {
                Text(model.operation == .move ? "Copy receipts: \(copyCount)" : "Verified copies: \(copyCount)")
                    .foregroundStyle(.secondary)
                ForEach(results, id: \.inputID) { result in
                    if let inputName = name(result.inputID) {
                        resultRow(result, name: inputName, id: "batch.result." + inputName)
                        Divider()
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Batch results")
            .accessibilityIdentifier("batch.ledger")
        }
    }

    private var followUpResults: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Follow-up Results").font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(model.followUps, id: \.ledger.job.jobID) { followUp in
                ForEach(followUp.ledger.results, id: \.inputID) { result in
                    resultRow(result, name: followUp.name, id: "batch.followUp." + followUp.name)
                    Divider()
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("batch.followUps")
    }

    private func moveCopy(_ label: String, revision: BatchMoveEvidence.ResultRevision,
                          outputs: [BatchOutputReceipt], id: String) -> some View {
        LabeledContent(label) {
            if let output = outputs.first(where: { $0.resultRevision == revision.binding }) {
                HStack {
                    status(output.name, id: id)
                    Text(output.byteCount.formatted(.byteCount(style: .file))).foregroundStyle(.secondary)
                }
            } else {
                Text("No recorded receipt for \(revision.selectedName)").foregroundStyle(.secondary)
            }
        }
    }

    private func resultRow(_ result: FileResult, name: String, id: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).fontWeight(.medium)
            switch result.outcome {
            case .completed:
                status("Completed", id: "batch.outcome")
            case .failed(let reason, _, _):
                status("Failed", id: "batch.outcome")
                let message = switch (model.operation, reason) {
                case (.create, .unsupportedContent), (.create, .unsupportedFormat):
                    "This input uses content outside the supported Create profile."
                case (.ocr, .fidelityRequiresReview): "OCR needs review. No copy was saved."
                case (.convert, .unsupportedFormat): "This conversion format is unavailable for the selected input or destination."
                case (.presentation, .fidelityRequiresReview), (.removePresentation, .fidelityRequiresReview):
                    "This presentation edit needs fidelity review. Batch saved no copy for this row."
                default: BatchViewModel.reason(reason)
                }
                status(message, id: "batch.reason")
            case .cancelled:
                status("Cancelled", id: "batch.outcome")
            case .skipped(let reason, let disposition):
                status("Skipped", id: "batch.outcome")
                status(disposition == .notStarted ? "Not started" : BatchViewModel.reason(reason), id: "batch.reason")
            }
            if let move = result.moveEvidence {
                status("Private source and target revisions committed together.", id: "batch.move.commit")
                moveCopy("Remaining Source Copy", revision: move.source, outputs: result.committedOutputs,
                         id: "batch.move.sourceReceipt")
                moveCopy("Updated Target Copy", revision: move.destination, outputs: result.committedOutputs,
                         id: "batch.move.targetReceipt")
            } else {
                ForEach(result.committedOutputs, id: \.receiptID) { output in
                    HStack {
                        status(output.name, id: "batch.output")
                        Text(output.byteCount.formatted(.byteCount(style: .file)))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if window.application.batchContinuationIntent(jobID: result.jobID, inputID: result.inputID) != nil {
                let action = if case .skipped = result.outcome { "Continue" } else { "Retry" }
                Button("\(action) \(name)…") { Task { await model.continueRow(result, name: name, in: window) } }
                    .disabled(!canConfigure)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
        .accessibilityIdentifier(id)
    }

    private func status(_ text: String, id: String) -> some View {
        Text(text).accessibilityIdentifier(id).accessibilityValue(text)
    }
}
