import CoreGraphics
import SwiftUI

/// Native inspector over the existing worker-tile reader. Input fields retain
/// their ordinary text UndoManager until a successful document commit restores
/// document focus; document Undo/Redo continue to use immutable store revisions.
@MainActor struct EditorView: View {
    @Bindable var reader: ReaderDocumentState
    @Bindable var editor: EditorViewModel
    var selectResource: @MainActor (EditorResourcePurpose) async -> Void = { _ in }
    var selectExtraction: @MainActor (ImageArtifactFormat) async -> FileAccessSelection? = { _ in nil }
    @State private var extractionFormat: ImageArtifactFormat = .png

    init(reader: ReaderDocumentState,
         selectResource: @escaping @MainActor (EditorResourcePurpose) async -> Void = { _ in },
         selectExtraction: @escaping @MainActor (ImageArtifactFormat) async -> FileAccessSelection? = { _ in nil }) {
        self.reader = reader; editor = reader.editor
        self.selectResource = selectResource; self.selectExtraction = selectExtraction
    }
    private var disabled: Bool { editor.busy || reader.commandsBlocked || !reader.canRead }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Edit PDF").font(.headline)
                Spacer()
                Button("Close Inspector", systemImage: "xmark") { editor.hide(); reader.restoreDocumentFocus() }
                    .labelStyle(.iconOnly).help("Close Inspector").disabled(editor.busy)
            }.padding(12)
            Divider()
            Form {
                Section {
                    Picker("Tool", selection: $editor.draft.tool) {
                        ForEach(EditorTool.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.accessibilityLabel("Tool")
                    Picker("Action", selection: $editor.draft.action) {
                        ForEach(editor.actions, id: \.self) { Text($0.rawValue).tag($0) }
                    }.accessibilityLabel("Action")
                }
                if editor.draft.tool != .metadata && editor.draft.tool != .geometry {
                    selectionSection
                }
                switch editor.draft.tool {
                case .text: textSection
                case .image: imageSection
                case .link: linkSection
                case .attachment: attachmentSection
                case .presentation: presentationSection
                case .metadata: metadataSection
                case .geometry: geometrySection
                }
                if editor.draft.tool == .text || editor.draft.tool == .presentation { styleSection }
                if needsFrame { frameSection }
                Section {
                    Text("Save creates a new copy. Unsupported content is refused without changing the PDF.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .accessibilityIdentifier("editor.form")
            .disabled(disabled)
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Button(editor.draft.tool == .text && editor.draft.action != .remove ? "Preview Text Edit" : "Apply Edit") {
                    Task { await editor.submit(reader: reader) }
                }.buttonStyle(.borderedProminent).accessibilityIdentifier("editor.apply").disabled(disabled)
                if let error = editor.errorMessage {
                    Text(error).foregroundStyle(.red).textSelection(.enabled)
                        .accessibilityIdentifier("editor.error").accessibilityValue(error)
                }
                Text(editor.status).font(.callout).foregroundStyle(.secondary)
                    .accessibilityIdentifier("editor.status").accessibilityValue(editor.status)
                HStack {
                    Text(reader.model.snapshot.dirty ? "Edited" : "Unchanged")
                        .accessibilityIdentifier("editor.dirty").accessibilityValue(reader.model.snapshot.dirty ? "Edited" : "Unchanged")
                    Spacer()
                    Button("Undo") { Task { await reader.moveHistory(redo: false) } }.disabled(!reader.canUndo || editor.busy)
                    Button("Redo") { Task { await reader.moveHistory(redo: true) } }.disabled(!reader.canRedo || editor.busy)
                    if editor.busy {
                        ProgressView().controlSize(.small)
                        Button("Cancel Edit") { Task { await reader.model.cancelCurrentOperation() } }
                            .disabled(reader.model.presentation.operationID == nil || reader.model.presentation.cancellationRequested)
                    }
                }
            }.padding(12)
        }
        .frame(minWidth: 310, idealWidth: 340, maxWidth: 380)
        .background(.background)
        .onChange(of: editor.draft.tool) { _, tool in
            if tool == .image { editor.hitKind = .image }
            else if tool == .link || tool == .attachment { editor.hitKind = .link }
            else if tool == .presentation { editor.hitKind = .presentation }
            else if tool == .text { editor.hitKind = .text }
            if !editor.actions.contains(editor.draft.action) { editor.draft.action = editor.actions[0] }
            if tool == .metadata { Task { await editor.loadMetadata(reader: reader) } }
            if tool == .geometry, let page = reader.displayPayload?.pages.first(where: { $0.pageID == reader.selectedPageID }) {
                let crop = page.geometry.cropBox
                editor.draft.x = crop.x; editor.draft.y = crop.y; editor.draft.width = crop.width; editor.draft.height = crop.height
                editor.draft.mediaWidth = page.geometry.mediaBox.width; editor.draft.mediaHeight = page.geometry.mediaBox.height
                editor.draft.range = reader.pageString
            }
        }
        .sheet(isPresented: Binding(get: { editor.preview != nil || editor.pendingSignature != nil }, set: { if !$0 { editor.cancelReview() } })) {
            if let preview = editor.preview {
                EditorTextPreviewView(preview: preview.value,
                    accept: { Task { await editor.acceptPreview(reader: reader) } }, cancel: { editor.cancelReview() })
            } else if editor.pendingSignature != nil {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Certificate Signature Warning").font(.title2)
                    Text(SignatureInvalidationWarning.message)
                    Text("This profile may still refuse unsupported signed content. Acknowledgement applies only to this exact prepared command and revision.")
                    HStack {
                        Spacer()
                        Button("Cancel", role: .cancel) { editor.cancelReview() }.keyboardShortcut(.cancelAction)
                        Button("Acknowledge and Continue") { Task { await editor.acceptSignature(reader: reader) } }
                            .buttonStyle(.borderedProminent)
                    }
                }.padding(24).frame(width: 430)
            }
        }
    }
    private var selectionSection: some View {
        Section("Select on page") {
            Picker("Select", selection: $editor.hitKind) {
                ForEach(EditorHitKind.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }.accessibilityLabel("Select")
            HStack {
                number("Hit X", $editor.hitX); number("Hit Y", $editor.hitY)
            }
            Button("Select at Coordinates") { Task { await editor.hit(reader: reader) } }
                .help("PDF points, lower-left origin before page rotation. You may also click a painted element.")
            ForEach(editor.elements, id: \.token.engineObjectLocator) { element in
                Button { editor.choose(element, reader: reader) } label: {
                    VStack(alignment: .leading) {
                        Text(element.kind.rawValue.capitalized + " occurrence")
                        if case .text(let descriptor) = element.payload { Text(descriptor.text).lineLimit(2).foregroundStyle(.secondary) }
                        else { Text(element.token.engineObjectLocator).font(.caption).lineLimit(1).truncationMode(.middle) }
                    }
                }
                .accessibilityValue(editor.selection == element ? "Selected" : "Unselected")
            }
            if let selection = editor.selection, !selection.editability.editable { Text(selection.editability.reason ?? "Unsupported selection").foregroundStyle(.secondary) }
        }
    }
    private var textSection: some View {
        Section("Text") {
            if editor.draft.action != .remove {
                TextField("Text Content", text: $editor.draft.text, axis: .vertical).lineLimit(2...6)
                    .accessibilityLabel("Text Content")
                Button("Choose TrueType Font…") { Task { await selectResource(.font) } }
                if let resource = editor.resource, resource.purpose == .font { Text(resource.displayName).font(.caption) }
                Text("New text needs an explicitly selected TrueType font, at most 256 KiB. Existing text may reuse a qualified source font. Missing glyphs, collections and unsupported fonts are refused.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if editor.draft.action == .add { originFields }
        }
    }
    private var imageSection: some View {
        Section("Image") {
            if editor.draft.action == .add || editor.draft.action == .replace {
                Button("Choose Image…") { Task { await selectResource(.image) } }
                if let resource = editor.resource, resource.purpose == .image { Text(resource.displayName).font(.caption) }
                Text("Opaque PNG or 8-bit RGB sRGB JPEG, at most 256 KiB. Color and alpha profiles are checked by the worker.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if editor.draft.action == .crop {
                number("Image Crop X", $editor.draft.cropX); number("Image Crop Y", $editor.draft.cropY)
                number("Image Crop Width", $editor.draft.cropWidth); number("Image Crop Height", $editor.draft.cropHeight)
                Text("Image-local crop within the unit square (0–1), preserving the selected occurrence transform.").font(.caption).foregroundStyle(.secondary)
            }
            if editor.draft.action == .rotate {
                Picker("Rotation", selection: $editor.draft.degrees) { ForEach([90, 180, 270], id: \.self) { Text("\($0)°").tag($0) } }.accessibilityLabel("Rotation")
            }
            if editor.selection?.kind == .image {
                Picker("Extraction Format", selection: $extractionFormat) { Text("PNG").tag(ImageArtifactFormat.png); Text("Original JPEG").tag(ImageArtifactFormat.jpeg) }.accessibilityLabel("Extraction Format")
                Button("Extract Image…") {
                    Task { if let destination = await selectExtraction(extractionFormat) { await editor.extract(reader: reader, destination: destination) } }
                }
                Text("Original JPEG bytes are preserved. Other qualified images extract as PNG. A mismatched filename format is refused.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private var linkSection: some View {
        Section("Link") {
            Toggle("Internal Destination", isOn: $editor.draft.internalLink)
            if editor.draft.internalLink {
                TextField("Destination Page", value: $editor.draft.targetPage, format: .number).accessibilityLabel("Destination Page")
                Toggle("Fit Page", isOn: $editor.draft.fitDestination)
                if !editor.draft.fitDestination { number("Destination X", $editor.draft.targetX); number("Destination Y", $editor.draft.targetY) }
                Text("XYZ retains unchanged zoom.").font(.caption).foregroundStyle(.secondary)
            } else {
                TextField("Link URL", text: $editor.draft.url).accessibilityLabel("Link URL")
                Text("Only http/https links are supported. Editing never opens the link.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private var attachmentSection: some View {
        Section("Attachment") {
            Button("Choose Attachment…") { Task { await selectResource(.attachment) } }
            if let resource = editor.resource, resource.purpose == .attachment { Text(resource.displayName).font(.caption) }
            Text("Selected attachments are bounded to 512 KiB and are never opened automatically. Attachments without a saved appearance use a fixed display marker; saved PDF bytes retain the embedded file.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    private var presentationSection: some View {
        Section("Presentation") {
            Picker("Kind", selection: $editor.draft.presentationKind) {
                ForEach(PresentationKindValue.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }.accessibilityLabel("Kind")
            TextField("Page Range", text: $editor.draft.range).accessibilityLabel("Page Range")
            if editor.draft.presentationKind != .background {
                TextField("Presentation Text", text: $editor.draft.text).accessibilityLabel("Presentation Text")
            }
            number("Opacity", $editor.draft.opacity)
            if editor.draft.presentationKind != .background { originFields }
            if editor.draft.presentationKind == .bates {
                TextField("Bates Prefix", text: $editor.draft.prefix).accessibilityLabel("Bates Prefix")
                TextField("Bates Suffix", text: $editor.draft.suffix).accessibilityLabel("Bates Suffix")
                TextField("Bates Start", value: $editor.draft.batesStart, format: .number).accessibilityLabel("Bates Start")
                TextField("Bates Padding", value: $editor.draft.batesPadding, format: .number).accessibilityLabel("Bates Padding")
            }
            ForEach(editor.knownPresentations(reader: reader), id: \.spec.elementID) { value in
                Button("Edit " + value.spec.kind.rawValue + ": " + value.spec.value) { editor.choosePresentation(value, reader: reader) }
            }
            ForEach(editor.importedPresentations, id: \.selector.token.engineObjectLocator) { row in
                Button { editor.chooseImportedPresentation(row, reader: reader) } label: {
                    VStack(alignment: .leading) {
                        Text("Select imported " + row.primitive.rawValue)
                        if let q = row.selector.token.boundingQuads.first {
                            Text("At \(q.lowerLeft.x.formatted()), \(q.lowerLeft.y.formatted()) · \((q.lowerRight.x - q.lowerLeft.x).formatted()) × \((q.upperLeft.y - q.lowerLeft.y).formatted()) pt").font(.caption)
                        }
                    }
                }
                .accessibilityIdentifier("editor.imported." + row.selector.token.engineObjectLocator)
                .accessibilityValue(editor.selectedImportedPresentation == row ? "Selected" : "Unselected")
            }
            Text("Hit-test Presentation to inspect actual imported primitives. Choose a row and its presentation kind explicitly; change/remove applies only to that current occurrence. App-created items retain their separate mapping.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    private var metadataSection: some View {
        Section("Document information") {
            Button("Read Current Metadata") { Task { await editor.loadMetadata(reader: reader) } }
            Toggle("Change Title", isOn: $editor.draft.changeTitle)
            TextField("Document Title", text: $editor.draft.title).accessibilityLabel("Document Title").disabled(!editor.draft.changeTitle)
            Toggle("Change Author", isOn: $editor.draft.changeAuthor)
            TextField("Document Author", text: $editor.draft.author).accessibilityLabel("Document Author").disabled(!editor.draft.changeAuthor)
            Toggle("Change Subject", isOn: $editor.draft.changeSubject)
            TextField("Document Subject", text: $editor.draft.subject).accessibilityLabel("Document Subject").disabled(!editor.draft.changeSubject)
            Toggle("Change Keywords", isOn: $editor.draft.changeKeywords)
            TextField("Keywords (comma separated)", text: $editor.draft.keywords).accessibilityLabel("Keywords (comma separated)").disabled(!editor.draft.changeKeywords)
        }
    }
    private var geometrySection: some View {
        Section("Page geometry") {
            TextField("Page Range", text: $editor.draft.range).accessibilityLabel("Page Range")
            Toggle("Change Page Size", isOn: $editor.draft.resizeMedia)
            if editor.draft.resizeMedia { number("Page Width", $editor.draft.mediaWidth); number("Page Height", $editor.draft.mediaHeight) }
            Text("The crop must lie inside the selected media box. Other pages and rotation remain unchanged.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    private var styleSection: some View {
        Section("Style") {
            if editor.draft.tool == .text, editor.draft.action == .change {
                Text("Change retains source size/color/alignment. Choose Format to change styling; selected font substitution is reviewed separately.").font(.caption).foregroundStyle(.secondary)
            }
            if editor.draft.tool != .presentation || editor.draft.presentationKind != .background {
                TextField("Font Name", text: $editor.draft.fontName).accessibilityLabel("Font Name")
                number("Font Size", $editor.draft.fontSize)
                Picker("Alignment", selection: $editor.draft.alignment) {
                    ForEach(TextAlignmentValue.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }.accessibilityLabel("Alignment")
            }
            if editor.draft.tool == .presentation && editor.draft.presentationKind == .background {
                // Color is the background's primary editable value, not an
                // optional text-style detail hidden behind a disclosure.
                number("Red", $editor.draft.red); number("Green", $editor.draft.green); number("Blue", $editor.draft.blue)
            } else {
                DisclosureGroup("RGB Color (0–1)") {
                    number("Red", $editor.draft.red); number("Green", $editor.draft.green); number("Blue", $editor.draft.blue)
                }
            }
        }
    }
    private var needsFrame: Bool {
        editor.draft.tool == .geometry || (editor.draft.tool == .text && editor.draft.action != .remove)
            || (editor.draft.tool == .image && [.add, .move].contains(editor.draft.action))
            || (editor.draft.tool == .link && editor.draft.action == .add)
    }
    private var frameSection: some View {
        Section(editor.draft.tool == .text ? "Text Layout Frame" : "Bounds / Crop") {
            number("X", $editor.draft.x); number("Y", $editor.draft.y)
            number("Width", $editor.draft.width); number("Height", $editor.draft.height)
            Text("PDF points, lower-left origin before page rotation.").font(.caption).foregroundStyle(.secondary)
            if editor.draft.tool == .text {
                Text("This adjustable layout frame is separate from the selected ink bounds. Enlarge it inside the page for a replacement font; a frame that cannot fit the text is refused.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private var originFields: some View { HStack { number("Baseline X", $editor.draft.originX); number("Baseline Y", $editor.draft.originY) } }
    private func number(_ title: String, _ value: Binding<Double>) -> some View {
        TextField(title, value: value, format: .number.precision(.fractionLength(0...3))).accessibilityLabel(title)
    }
}

@MainActor struct EditorTextPreviewView: View {
    let preview: T033TextPreview
    let accept: () -> Void
    let cancel: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Review Text Layout").font(.title2)
            Text("Requested: \(preview.requestedFont)\nActual: \(preview.actualFont)")
            Text(preview.substitutionRequired ? "Font substitution or reflow requires your acceptance." : "Review the measured glyph layout before applying.")
            if let image = raster {
                Image(decorative: image, scale: 1).resizable().interpolation(.none).scaledToFit()
                    .frame(width: 256, height: 256).background(.white).border(Color.secondary)
                    .accessibilityLabel("Actual Core Text reflow preview")
            }
            Text("\(preview.glyphCount) glyphs · \(preview.lineCount) lines").foregroundStyle(.secondary)
            Text("The preview is bound to this source, revision, command, font and frame. Changing an input requires a new preview.")
                .font(.callout)
            HStack { Spacer(); Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
                Button("Accept Text Preview", action: accept).keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent) }
        }.padding(24).frame(width: 430)
    }
    private var raster: CGImage? {
        let r = preview.raster
        guard let provider = CGDataProvider(data: r.rgba as CFData) else { return nil }
        return CGImage(width: r.width, height: r.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: r.width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
