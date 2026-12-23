import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

struct ExportControls {
    var format: ConversionFormat = .docx
    var range = ""
    var dpi = "144"
    var transparent = false
    var quality = 0.85
    var multipage = false

    var raster: Bool { [.png, .jpeg, .tiff, .gif].contains(format) }
    var fileExtension: String { format == .jpeg ? "jpg" : format.rawValue }
    var saveHint: String? {
        if format == .html { return "HTML is saved with a sibling folder for local images." }
        if format == .csv || (raster && !(format == .tiff && multipage)) {
            return "If export produces multiple files, they are saved as numbered siblings of this filename."
        }
        return nil
    }

    static func label(_ format: ConversionFormat) -> String {
        switch format {
        case .docx: "Word"
        case .xlsx: "Excel"
        case .pptx: "PowerPoint"
        case .txt: "Text"
        default: format.rawValue.uppercased()
        }
    }

    static func pages(_ text: String, count: Int, limit: Int = 100) throws -> [Int] {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            guard count > 0 else { throw OperationError(code: .unsupportedContent) }
            guard count <= limit else { throw OperationError(code: .resourceLimit) }
            return Array(0..<count)
        }
        var output: [Int] = []
        guard text.utf8.count <= 4096 else { throw OperationError(code: .resourceLimit) }
        for segment in text.split(separator: ",", omittingEmptySubsequences: false) {
            let bounds = segment.split(separator: "-", omittingEmptySubsequences: false).map {
                Int($0.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            guard (1...2).contains(bounds.count), let start = bounds[0], let end = bounds[bounds.count - 1],
                  start > 0, start <= end, end <= count else { throw OperationError(code: .unsupportedContent) }
            guard end - start < limit - output.count else { throw OperationError(code: .resourceLimit) }
            output.append(contentsOf: (start - 1)...(end - 1))
        }
        return output
    }

    func options() throws -> ConversionOptions {
        let resolution = Double(dpi) ?? .nan
        let options: ConversionOptions
        switch format {
        case .docx: options = .docx(.init(editableText: true, tables: true, images: true, pageBreaks: true))
        case .xlsx: options = .xlsx(.init(typedCells: true, inferFormulas: false))
        case .pptx: options = .pptx(.init(editableText: true, rasterOnly: false))
        case .csv: options = .csv(.init(encoding: "UTF-8", perTable: true, formulaPrefixes: "neutralize"))
        case .rtf: options = .rtf(.init(styles: true, readingOrder: "explicit"))
        case .txt: options = .txt(.init(encoding: "UTF-8", pageSeparator: "\u{000C}", ocr: false))
        case .png: options = .png(.init(dpi: resolution, colorProfile: "sRGB", alpha: transparent, background: transparent ? "transparent" : "white"))
        case .jpeg: options = .jpeg(.init(dpi: resolution, colorProfile: "sRGB", quality: quality, background: "white"))
        case .tiff: options = .tiff(.init(dpi: resolution, colorProfile: "sRGB", frames: multipage ? "multipage" : "separate", bitDepth: 8))
        case .gif: options = .gif(.init(dpi: resolution, frames: "separate", animation: false, paletteLoss: "review"))
        case .xml: options = .xml(.init(schemaVersion: 1, finiteCoordinates: true))
        case .html: options = .html(.init(assets: "local", scripts: false, remoteResources: false))
        case .pdf: throw OperationError(code: .unsupportedFormat)
        }
        try options.validate()
        return options
    }
}

@MainActor @Observable final class T101PanelOperation {
    nonisolated struct Disclosure: Identifiable, Sendable {
        let id = UUID()
        let lines: [String]
    }

    var visible = false
    var status: String?
    private(set) var disclosure: Disclosure?
    var work: Task<Void, Never>?
    @ObservationIgnored private var decision: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var answer: Bool?

    func cancel() { work?.cancel(); finish(false) }

    func confirm(_ lines: [String]) async -> Bool {
        let item = Disclosure(lines: lines)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled, decision == nil else { continuation.resume(returning: false); return }
                decision = continuation
                disclosure = item
            }
        } onCancel: {
            Task { @MainActor in
                if self.disclosure?.id == item.id { self.finish(false) }
            }
        }
    }

    func dismiss(_ accepted: Bool) {
        guard disclosure != nil else { return }
        answer = accepted
        disclosure = nil
    }

    func didDismiss() {
        finish(answer ?? false)
    }

    private func finish(_ accepted: Bool) {
        let pending = decision
        decision = nil
        answer = nil
        disclosure = nil
        pending?.resume(returning: accepted)
    }
}

@MainActor struct T101DisclosureSheet: ViewModifier {
    let operation: T101PanelOperation
    let title: String
    let accept: String

    func body(content: Content) -> some View {
        content.sheet(item: Binding(get: { operation.disclosure }, set: { if $0 == nil { operation.dismiss(false) } }),
                      onDismiss: { operation.didDismiss() }) { value in
            VStack(alignment: .leading, spacing: 12) {
                Text(title).font(.headline)
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(value.lines.indices, id: \.self) { Text(value.lines[$0]).textSelection(.enabled) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { operation.dismiss(false) }
                        .keyboardShortcut(.cancelAction)
                    Button(accept) { operation.dismiss(true) }
                }
            }.padding().frame(width: 500, height: 330)
        }
    }
}

@MainActor @Observable final class ExportViewModel {
    let operation = T101PanelOperation()
    var controls = ExportControls()
    private(set) var saved: [URL] = []
    private(set) var choosing = false

    func start(_ window: ReaderWindowState) {
        guard operation.work == nil, window.canConvert, let document = window.active, let nativeWindow = window.nativeWindow,
              let service = window.application.service, let revision = document.model.snapshot.currentRevisionID else { return }
        let session = document.model.snapshot
        let options: ConversionOptions
        let pages: [Int]
        saved = []
        do {
            pages = try ExportControls.pages(controls.range, count: session.pageIDs.count)
            options = try controls.options()
        } catch {
            operation.status = "Check the page range and export options. \(ReaderWindowState.message(for: error))"
            return
        }
        guard window.application.beginCommand() else { return }
        let suffix = controls.fileExtension
        let saveHint = controls.saveHint
        let name = (document.title as NSString).deletingPathExtension + "." + suffix
        choosing = true
        operation.status = "Choose an export destination…"
        operation.work = Task {
            defer { window.application.admission.end(); operation.work = nil; choosing = false }
            guard let destination = await ReaderPanels.save(in: nativeWindow, title: document.title,
                contentTypes: [UTType(filenameExtension: suffix) ?? .data], outputName: name, review: saveHint,
                report: { self.operation.status = $0 ?? "Choose an export destination…" }) else {
                operation.status = "Export cancelled"; return
            }
            choosing = false
            operation.status = "Exporting…"
            do {
                let outcome = try await ConversionCoordinator(reader: service).export(session.sessionID, revision: revision,
                    pages: pages, options: options, destination: destination) { disclosure in
                    let rows = (disclosure.table ?? []) + disclosure.fidelity.map { "\($0.property): \($0.reason)" }
                    return await self.operation.confirm(rows)
                }
                saved = outcome.saved
                if let failure = outcome.failure {
                    window.application.recordFailure(OperationError(code: failure))
                }
                if outcome.cleanupWarning != nil, outcome.failure != .recoveryRequired {
                    window.application.recordFailure(OperationError(code: .recoveryRequired))
                }
                operation.status = Self.status(for: outcome)
            } catch {
                window.application.recordFailure(error)
                operation.status = (error is CancellationError || (error as? OperationError)?.code == .cancelled)
                    ? "Export cancelled" : ReaderWindowState.message(for: error)
            }
        }
    }

    static func status(for outcome: ConversionCoordinator.Outcome) -> String {
        let residue = outcome.htmlFolderResidue
        var status: String
        switch outcome.failure {
        case .cancelled:
            status = "Export cancelled."
            if !outcome.saved.isEmpty { status += " Confirmed files were kept." }
            else if residue == nil { status += " Nothing was saved." }
        case .fidelityRequiresReview where outcome.saved.isEmpty && outcome.failedName == nil && residue == nil:
            status = "Export review declined. Nothing was saved."
        case let failure?:
            let prefix = ReaderWindowState.message(for: OperationError(code: failure))
            status = outcome.failedName.map { "\(prefix) Failed file: \($0)." } ?? prefix
        case nil:
            status = outcome.cleanupWarning == nil ? "Export complete" : "Export complete."
        }
        if outcome.cleanupWarning != nil || residue != nil, !outcome.saved.isEmpty, outcome.failure != .cancelled {
            status += " Confirmed files were kept."
        }
        if outcome.cleanupWarning != nil {
            status += " Cleanup could not be confirmed; recovery is required before further work."
        }
        if let residue {
            if outcome.saved.isEmpty { status += " No export files were verified." }
            switch residue.disposition {
            case .confirmedInstalled:
                status += " Export created the HTML asset folder ‘\(residue.name)’; it may still be in the selected location."
            case .possiblyRetained:
                status += " The HTML asset folder ‘\(residue.name)’ may remain in the selected location; its current identity is unconfirmed."
            }
            status += " Check the selected location in Finder."
            if outcome.failure != .recoveryRequired, outcome.cleanupWarning == nil {
                status += " If you export again, choose a different base name."
            }
        }
        return status
    }
}

@MainActor struct ExportView: View {
    let window: ReaderWindowState
    @Bindable var model: ExportViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Export PDF").font(.headline)
                    Spacer()
                    Button("Close") { model.operation.visible = false }.disabled(model.operation.work != nil)
                }
                Group {
                    Picker("Export Format", selection: $model.controls.format) {
                        ForEach(ConversionRegistry.exports, id: \.self) { Text(ExportControls.label($0)).tag($0) }
                    }.accessibilityLabel("Export Format")
                    TextField("Page Range", text: $model.controls.range, prompt: Text("All pages, or e.g. 3,1"))
                        .accessibilityLabel("Page Range")
                    if [.txt, .csv].contains(model.controls.format) {
                        Picker("Text Encoding", selection: .constant("UTF-8")) { Text("UTF-8").tag("UTF-8") }
                            .accessibilityLabel("Text Encoding")
                    }
                    if model.controls.raster {
                        TextField("DPI", text: $model.controls.dpi)
                            .accessibilityLabel("DPI")
                        Picker("Color Profile", selection: .constant("sRGB")) { Text("sRGB").tag("sRGB") }
                            .accessibilityLabel("Color Profile")
                        Picker("Background", selection: $model.controls.transparent) {
                            Text("White").tag(false)
                            if model.controls.format == .png { Text("Transparent").tag(true) }
                        }.accessibilityLabel("Background").onChange(of: model.controls.format) { _, format in
                            if format != .png { model.controls.transparent = false }
                        }
                    }
                    if model.controls.format == .jpeg { Slider(value: $model.controls.quality, in: 0...1) { Text("Quality") } }
                    if model.controls.format == .tiff { Toggle("Multipage TIFF", isOn: $model.controls.multipage) }
                }.disabled(model.operation.work != nil)
                Text("Profile: " + ConversionRegistry.profile(model.controls.format)).foregroundStyle(.secondary)
                HStack {
                    Button("Export") { model.start(window) }.disabled(!window.canConvert || model.operation.work != nil)
                    if model.operation.work != nil {
                        ProgressView().controlSize(.small)
                        Button("Cancel") { model.operation.cancel() }.disabled(model.choosing)
                    }
                }
                if let status = model.operation.status {
                    Text(status).accessibilityIdentifier("conversion.status").accessibilityValue(status)
                }
                ForEach(model.saved, id: \.self) { Text($0.lastPathComponent).textSelection(.enabled) }
            }.padding()
        }.frame(width: 380)
        .modifier(T101DisclosureSheet(operation: model.operation, title: "Review conversion fidelity", accept: "Save Anyway"))
    }
}

/// Native Create PDF controls over the qualified T063 creation coordinator.
/// Destinations are chosen with the ordinary Save panel before the worker runs;
/// every output is a new exclusive copy and the inputs are never modified.
@MainActor @Observable final class PDFCreationViewModel {
    enum Source: String, CaseIterable, Identifiable {
        case files = "Files", blank = "Blank", clipboard = "Clipboard"
        var id: String { rawValue }
    }

    nonisolated struct HTMLImage: Identifiable {
        let id = UUID()
        var identifier: String
        let selection: FileAccessSelection
        let name: String
    }

    struct Item: Identifiable {
        let id = UUID()
        let name: String
        let format: ConversionFormat
        let selection: FileAccessSelection
        var pdf: PDFCreationCoordinator.InspectedPDF?
        /// One-based, comma-separated, in output order. Empty means the default.
        var pages = ""
        var frames = "1"
        var slides = ""
        var sheets = ""
        var images: [HTMLImage] = []
    }

    nonisolated struct Paste {
        let kind: ConversionPasteKind
        let bytes: Data
    }

    nonisolated static let blankSizes: [(name: String, width: String, height: String)] = [
        ("US Letter", "612", "792"), ("A4", "595.28", "841.89")
    ]

    var visible = false
    var source: Source = .files
    private(set) var items: [Item] = []
    var order = ""
    var combination: ConversionCombination = .combined
    var width = "612"
    var height = "792"
    private(set) var paste: Paste?
    private(set) var status = "Choose inputs"
    private(set) var error: String?
    private(set) var busy = false
    private(set) var cancelling = false
    private(set) var outputs: [URL] = []

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var coordinator: PDFCreationCoordinator?
    @ObservationIgnored private var stageRoot: URL?

    static func format(for url: URL) -> ConversionFormat? {
        switch url.pathExtension.lowercased() {
        case "pdf": .pdf
        case "docx": .docx
        case "xlsx": .xlsx
        case "pptx": .pptx
        case "png": .png
        case "jpg", "jpeg": .jpeg
        case "tif", "tiff": .tiff
        case "gif": .gif
        case "rtf": .rtf
        case "txt": .txt
        case "html", "htm": .html
        default: nil
        }
    }

    static var inputTypes: [UTType] {
        ["pdf", "docx", "xlsx", "pptx", "png", "jpg", "jpeg", "tif", "tiff", "gif", "rtf", "txt", "html", "htm"]
            .compactMap { UTType(filenameExtension: $0) }
    }

    static func label(_ format: ConversionFormat) -> String {
        switch format {
        case .pdf: "PDF"
        case .docx: "Word"
        case .xlsx: "Excel"
        case .pptx: "PowerPoint"
        case .png: "PNG"
        case .jpeg: "JPEG"
        case .tiff: "TIFF"
        case .gif: "GIF"
        case .rtf: "RTF"
        case .txt: "Plain Text"
        case .html: "Static HTML"
        case .csv: "CSV"
        case .xml: "XML"
        }
    }

    var canStart: Bool {
        guard !busy else { return false }
        switch source {
        case .files: return !items.isEmpty
        case .blank: return Double(width) != nil && Double(height) != nil
        case .clipboard: return paste != nil
        }
    }

    func show() { visible = true }

    func close() {
        guard !busy else { cancel(); return }
        visible = false
        retireStageRoot()
    }

    func cancel() {
        guard busy else { return }
        cancelling = true
        status = "Cancelling…"
        task?.cancel()
    }

    func remove(_ item: Item) {
        guard !busy else { return }
        items.removeAll { $0.id == item.id }
        syncOrder()
    }

    func update(_ item: Item, _ change: (inout Item) -> Void) {
        guard !busy, let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        change(&items[index])
    }

    func move(_ item: Item, by offset: Int) {
        guard !busy, let index = items.firstIndex(where: { $0.id == item.id }),
              items.indices.contains(index + offset) else { return }
        items.swapAt(index, index + offset)
        syncOrder()
    }

    private func syncOrder() { order = items.map(\.name).joined(separator: ",") }

    // MARK: Explicit user actions

    func addFiles(window: ReaderWindowState) {
        guard !busy, !window.application.requiresRecovery, let native = window.nativeWindow,
              window.application.beginCommand() else { return }
        error = nil
        task = Task { @MainActor in
            defer { window.application.admission.end(); busy = false; cancelling = false; task = nil }
            let urls = await Self.openPanel(in: native, types: Self.inputTypes, multiple: true, title: "Add Files to a New PDF")
            guard !urls.isEmpty else { return }
            busy = true
            for url in urls {
                if Task.isCancelled { break }
                guard let format = Self.format(for: url), ConversionRegistry.inputs.contains(format) else {
                    error = "\(url.lastPathComponent) is not a supported input format."; continue
                }
                let name = url.lastPathComponent
                // Input File Order lists names separated by commas.
                guard !name.contains(","), name == name.trimmingCharacters(in: .whitespaces) else {
                    error = "\(name): rename the file without commas or leading/trailing spaces to order it."; continue
                }
                guard !items.contains(where: { $0.name == name }) else {
                    error = items.contains(where: { $0.selection.selectedURL == url })
                        ? "\(name) is already listed. Repeat its pages with its page list instead."
                        : "Another input is already named \(name). Rename one of the files to combine them."
                    continue
                }
                let selection = FileAccessSelection(id: UUID(), selectedURL: url, role: .sourceRead)
                var item = Item(name: name, format: format, selection: selection)
                if format == .pdf {
                    do {
                        // Worker-side read-only inspection fixes the page
                        // identities, revision and copy permission before start.
                        item.pdf = try await creationCoordinator(window).inspectPDF(selection)
                    } catch {
                        self.error = "\(name): " + Self.message(for: error)
                        window.application.recordFailure(error)
                        continue
                    }
                }
                items.append(item)
            }
            syncOrder()
            status = Task.isCancelled ? "Adding cancelled" : (items.isEmpty ? "Choose inputs" : "Ready")
        }
    }

    func addImage(to item: Item, window: ReaderWindowState) {
        guard !busy, !window.application.requiresRecovery, let native = window.nativeWindow,
              window.application.beginCommand() else { return }
        task = Task { @MainActor in
            defer { window.application.admission.end(); task = nil }
            let urls = await Self.openPanel(in: native, types: [.png, .jpeg], multiple: false,
                title: "Choose an Image Referenced by \(item.name)")
            guard let url = urls.first else { return }
            update(item) { $0.images.append(.init(identifier: url.lastPathComponent,
                selection: .init(id: UUID(), selectedURL: url, role: .sourceRead), name: url.lastPathComponent)) }
        }
    }

    /// One explicit pasteboard snapshot per click; there is no polling.
    func capturePasteboard() {
        guard !busy else { return }
        error = nil
        let board = NSPasteboard.general
        let captured: Paste?
        if let data = board.data(forType: .pdf) { captured = .init(kind: .pdf, bytes: data) }
        else if let data = board.data(forType: .png) { captured = .init(kind: .image, bytes: data) }
        else if let text = board.string(forType: .string), !text.isEmpty { captured = .init(kind: .text, bytes: Data(text.utf8)) }
        else { captured = nil }
        guard let captured else { paste = nil; error = "The clipboard has no text, PNG image or PDF."; return }
        guard captured.bytes.count <= PDFCreationStageInputs.maximumPasteBytes else {
            paste = nil; error = "The clipboard content is larger than 256 KB."; return
        }
        paste = captured
        status = "Clipboard captured"
    }

    var pasteDescription: String? {
        guard let paste else { return nil }
        let kind = switch paste.kind { case .text: "text"; case .image: "PNG image"; case .pdf: "PDF" }
        return "Captured clipboard \(kind), \(ByteCountFormatter.string(fromByteCount: Int64(paste.bytes.count), countStyle: .file))"
    }

    func start(window: ReaderWindowState) {
        guard canStart, !window.application.requiresRecovery, let native = window.nativeWindow,
              window.application.beginCommand() else { return }
        error = nil; outputs = []
        let plan: [(name: String, input: PDFCreationCoordinator.Input)]
        do { plan = try buildInputs() } catch {
            window.application.admission.end()
            self.error = (error as? CreationInputError)?.message ?? Self.message(for: error)
            return
        }
        let separate = combination == .separate && plan.count > 1
        busy = true; cancelling = false; status = "Choose where to save"
        task = Task { @MainActor in
            defer { busy = false; cancelling = false; task = nil; window.application.admission.end() }
            var destinations: [FileAccessSelection] = []
            let names = separate ? plan.map(\.name) : [plan.count == 1 ? plan[0].name : "Combined"]
            for (index, name) in names.enumerated() {
                let review = separate ? "PDF \(index + 1) of \(names.count): \(name)" : nil
                guard let destination = await ReaderPanels.save(in: native, title: name,
                    outputName: (name as NSString).deletingPathExtension + ".pdf", review: review,
                    report: { self.error = $0 }) else {
                    status = "Creation cancelled"; error = nil; return
                }
                guard !destinations.contains(where: { $0.selectedURL?.standardizedFileURL == destination.selectedURL?.standardizedFileURL }) else {
                    status = "Creation cancelled"; error = "Choose a different filename for each new PDF."; return
                }
                destinations.append(destination)
            }
            status = "Creating PDF…"
            do {
                let outcome = try await creationCoordinator(window).create(plan.map(\.input),
                    combination: separate ? .separate : .combined, destinations: destinations,
                    review: { reviews in await self.confirm(reviews, destinations: destinations, in: native) })
                outputs = outcome.published.compactMap { published in
                    destinations.first { $0.id == published.destinationID }?.selectedURL
                }
                if let failure = outcome.failure {
                    window.application.recordFailure(failure)
                    let failed = outcome.failedDestinationID.flatMap { id in destinations.first { $0.id == id }?.selectedURL?.lastPathComponent }
                    status = "Created \(outcome.published.count) of \(destinations.count) PDFs"
                    error = (failed.map { "\($0) was not saved: " } ?? "") + Self.message(for: failure)
                } else {
                    status = outcome.published.count > 1 ? "PDFs created" : "PDF created"
                }
            } catch {
                let code = (error as? OperationError)?.code
                if error is CancellationError || code == .cancelled {
                    status = "Creation cancelled"; self.error = "Nothing was saved."
                } else if code == .fidelityRequiresReview {
                    status = "Creation cancelled"; self.error = "Review was declined. Nothing was saved."
                } else {
                    status = "Creation failed"; self.error = Self.message(for: error)
                    window.application.recordFailure(error)
                }
            }
        }
    }

    // MARK: Inputs

    nonisolated struct CreationInputError: Error { let message: String }

    private func buildInputs() throws -> [(name: String, input: PDFCreationCoordinator.Input)] {
        switch source {
        case .blank:
            return [("Blank page", try Self.blank(width: width, height: height))]
        case .clipboard:
            guard let paste else { throw CreationInputError(message: "Capture the clipboard first.") }
            return [("Clipboard", .paste(paste.kind, paste.bytes))]
        case .files:
            return try orderedItems().map { item in (item.name, .selected(try Self.selected(item))) }
        }
    }

    static func blank(width: String, height: String) throws -> PDFCreationCoordinator.Input {
        guard let w = Double(width.trimmingCharacters(in: .whitespaces)),
              let h = Double(height.trimmingCharacters(in: .whitespaces)),
              w.isFinite, h.isFinite, (1...14400).contains(w), (1...14400).contains(h) else {
            throw CreationInputError(message: "Enter a page width and height between 1 and 14400 points.")
        }
        return .blank(width: w, height: h)
    }

    private func orderedItems() throws -> [Item] {
        let names = order.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard names.count == items.count, Set(names).count == names.count,
              Set(names) == Set(items.map(\.name)) else {
            throw CreationInputError(message: "Input File Order must list each added file exactly once, separated by commas.")
        }
        return names.compactMap { name in items.first { $0.name == name } }
    }

    static func selected(_ item: Item) throws -> PDFCreationCoordinator.Selected {
        var value = PDFCreationCoordinator.Selected(selection: item.selection, format: item.format)
        switch item.format {
        case .pdf:
            guard let pdf = item.pdf else { throw CreationInputError(message: "\(item.name) was not inspected. Remove and add it again.") }
            value.pdf = pdf
            let ids = pdf.manifest.pageIDs
            let pages = try Self.numbers(item.pages, label: "Pages from \(item.name)", count: ids.count) ?? Array(ids.indices)
            value.range = OrderedPageRange(pageIDs: pages.map { ids[$0] })
        case .tiff, .gif:
            guard let frames = try Self.numbers(item.frames, label: "Frames from \(item.name)", count: nil) else {
                throw CreationInputError(message: "Enter the frames to use from \(item.name).")
            }
            value.frames = frames
        case .pptx:
            value.slides = try Self.numbers(item.slides, label: "Slides from \(item.name)", count: PDFCreationStageInputs.maximumPages)
        case .xlsx:
            value.sheets = try Self.sheets(item.sheets, name: item.name)
        case .html:
            var bindings: [String: FileAccessSelection] = [:]
            for image in item.images {
                let identifier = image.identifier.trimmingCharacters(in: .whitespaces)
                guard !identifier.isEmpty, bindings[identifier] == nil else {
                    throw CreationInputError(message: "Each image referenced by \(item.name) needs a distinct reference.")
                }
                bindings[identifier] = image.selection
            }
            value.htmlImages = bindings
        default: break
        }
        return value
    }

    /// Parses a one-based list such as "3,1-2,3" into zero-based ordinals,
    /// keeping the user's order and repetitions. Empty returns nil.
    nonisolated static func numbers(_ text: String, label: String, count: Int?) throws -> [Int]? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        var result: [Int] = []
        for part in trimmed.split(separator: ",", omittingEmptySubsequences: false) {
            let bounds = part.split(separator: "-", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard (1...2).contains(bounds.count), let first = Int(bounds[0]), let last = Int(bounds.last!),
                  first >= 1, last >= first, last <= (count ?? 10_000) else {
                throw CreationInputError(message: count.map { "\(label): use numbers from 1 to \($0), for example 3,1-2." }
                    ?? "\(label): use numbers such as 1,3-4.")
            }
            result.append(contentsOf: (first...last).map { $0 - 1 })
            guard result.count <= PDFCreationStageInputs.maximumPages else {
                throw CreationInputError(message: "\(label): at most \(PDFCreationStageInputs.maximumPages) entries.")
            }
        }
        return result
    }

    /// "1:A1:C10; 2:A1:B4" → one-based sheet numbers with cell ranges.
    nonisolated static func sheets(_ text: String, name: String) throws -> [ConversionSheetSelection]? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        return try trimmed.split(separator: ";").map { entry in
            let parts = entry.trimmingCharacters(in: .whitespaces).split(separator: ":", maxSplits: 1)
            guard parts.count == 2, let number = Int(parts[0]), number >= 1 else {
                throw CreationInputError(message: "Sheets from \(name): use entries such as 1:A1:C10; 2:A1:B4.")
            }
            let value = ConversionSheetSelection(ordinal: number - 1, range: String(parts[1]).uppercased())
            do { try value.validate() } catch {
                throw CreationInputError(message: "Sheets from \(name): \(parts[1]) is not a cell range such as A1:C10.")
            }
            return value
        }
    }

    // MARK: Review and messages

    private func confirm(_ reviews: [PDFCreationCoordinator.Review], destinations: [FileAccessSelection],
                         in window: NSWindow) async -> Bool {
        var lines: [String] = []
        for review in reviews {
            let name = destinations.first { $0.id == review.destinationID }?.selectedURL?.lastPathComponent ?? "PDF"
            for (index, reports) in review.candidate.fidelity.enumerated() {
                for report in reports where report.state != .observed {
                    lines.append("\(name), input \(index + 1): \(report.property) \(report.state.rawValue) — \(report.reason)")
                }
            }
        }
        let alert = NSAlert()
        alert.messageText = "Review conversion fidelity"
        alert.informativeText = (lines.prefix(12) + (lines.count > 12 ? ["…and \(lines.count - 12) more"] : []))
            .joined(separator: "\n") + "\n\nNothing has been saved yet."
        // Consent is a deliberate click: Save Anyway has no key equivalent; Escape cancels.
        alert.addButton(withTitle: "Save Anyway").keyEquivalent = ""
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        status = "Review required"
        let response = await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: window) { continuation.resume(returning: $0) }
        }
        status = "Creating PDF…"
        return response == .alertFirstButtonReturn
    }

    static func message(for error: any Error) -> String {
        if let error = error as? CreationInputError { return error.message }
        switch (error as? OperationError)?.code {
        case .unsupportedContent, .unsupportedFormat: return "This input uses content outside the supported conversion profile."
        case .fidelityRequiresReview: return "The conversion needs review before it can be saved."
        case .verificationFailed: return "The created PDF could not be verified. Nothing unverified was saved."
        default: return ReaderWindowState.message(for: error)
        }
    }

    // MARK: Coordinator and private stage root

    private func creationCoordinator(_ window: ReaderWindowState) async throws -> PDFCreationCoordinator {
        if let coordinator { return coordinator }
        guard let service = window.application.service else { throw OperationError(code: .workerCrashed) }
        // A private 0700 sibling of the reader workspace; each operation still
        // gets its own PrivateWorkspace below it.
        let root = service.workspaceURL.deletingLastPathComponent()
            .appendingPathComponent("LDUPdf-Create-" + UUID().uuidString, isDirectory: true)
        try await Task.detached {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700])
        }.value
        let grants = FileGrantStore(), diagnostics = ReaderPublicationDiagnostics()
        let publisher = OutputPublisher(grants: grants, privateWorkspaceURL: root,
            ioObserver: FileAccessNoopIOObserver(), diagnostics: diagnostics)
        let made = PDFCreationCoordinator(client: service.client, grants: grants, publisher: publisher,
            privateWorkspaceURL: root, diagnostics: diagnostics)
        stageRoot = root; coordinator = made
        return made
    }

    /// Non-recursive: a root still holding a retained stage stays in place.
    private func retireStageRoot() {
        guard let root = stageRoot else { return }
        if rmdir(root.path) == 0 { stageRoot = nil; coordinator = nil }
    }

    static func openPanel(in window: NSWindow, types: [UTType], multiple: Bool, title: String) async -> [URL] {
        let panel = NSOpenPanel()
        panel.title = title
        panel.allowedContentTypes = types
        panel.allowsMultipleSelection = multiple
        panel.canChooseDirectories = false
        return await withCheckedContinuation { continuation in
            panel.beginSheetModal(for: window) { continuation.resume(returning: $0 == .OK ? panel.urls : []) }
        }
    }
}

@MainActor struct ConvertView: View {
    let window: ReaderWindowState
    @Bindable var model: PDFCreationViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Create PDF").font(.headline)
                Spacer()
                Button("Close", systemImage: "xmark") { model.close() }.labelStyle(.iconOnly)
                    .help(model.busy ? "Cancel creation" : "Close")
            }
            Form {
                Picker("Create From", selection: $model.source) {
                    ForEach(PDFCreationViewModel.Source.allCases) { Text($0.rawValue).tag($0) }
                }.accessibilityLabel("Create From")
                switch model.source {
                case .files: files
                case .blank: blank
                case .clipboard: clipboard
                }
                if model.source == .files {
                    Picker("Output Mode", selection: $model.combination) {
                        Text("Combined").tag(ConversionCombination.combined)
                        Text("Separate").tag(ConversionCombination.separate)
                    }.accessibilityLabel("Output Mode")
                }
            }
            .formStyle(.grouped)
            .disabled(model.busy)
            HStack {
                if model.busy {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { model.cancel() }.disabled(model.cancelling)
                }
                Spacer()
                Button("Create PDF") { model.start(window: window) }
                    .disabled(!model.canStart || window.application.isBusy || window.application.requiresRecovery)
            }
            Text(model.status)
                .accessibilityIdentifier("conversion.status").accessibilityValue(model.status)
            if let error = model.error {
                Text(error).foregroundStyle(.red).textSelection(.enabled)
                    .accessibilityIdentifier("conversion.error").accessibilityValue(error)
            }
            if !model.outputs.isEmpty {
                ForEach(model.outputs, id: \.self) { url in
                    HStack {
                        Image(systemName: "checkmark.circle").foregroundStyle(.green).accessibilityHidden(true)
                        Text(url.lastPathComponent).textSelection(.enabled)
                        Spacer()
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                }
                .accessibilityIdentifier("conversion.outputs")
            }
        }
        .padding(12)
        .frame(width: 380)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder private var files: some View {
        Section {
            ForEach(model.items) { item in itemRow(item) }
            Button("Add Files…") { model.addFiles(window: window) }
                .disabled(window.application.isBusy || window.application.requiresRecovery)
        } header: { Text("Inputs") } footer: {
            Text("Supported: PDF, Word, Excel, PowerPoint, PNG, JPEG, TIFF, GIF, RTF, plain text and static HTML, within each bounded conversion profile.")
                .font(.caption).foregroundStyle(.secondary)
        }
        if !model.items.isEmpty {
            TextField("Input File Order", text: $model.order)
                .accessibilityLabel("Input File Order")
                .help("File names in output order, separated by commas")
        }
    }

    private func itemRow(_ item: PDFCreationViewModel.Item) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading) {
                    Text(item.name).lineLimit(1).truncationMode(.middle)
                    Text(PDFCreationViewModel.label(item.format) + " · " + ConversionRegistry.profile(item.format)
                         + (item.pdf.map { " · \($0.manifest.pageIDs.count) pages" } ?? ""))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Move Up", systemImage: "chevron.up") { model.move(item, by: -1) }.labelStyle(.iconOnly)
                    .disabled(model.items.first?.id == item.id)
                Button("Move Down", systemImage: "chevron.down") { model.move(item, by: 1) }.labelStyle(.iconOnly)
                    .disabled(model.items.last?.id == item.id)
                Button("Remove \(item.name)", systemImage: "minus.circle") { model.remove(item) }.labelStyle(.iconOnly)
            }
            PDFCreationItemOptions(item: item, currentItem: { model.items.first { $0.id == item.id } },
                update: { change in model.update(item, change) },
                addImage: { model.addImage(to: item, window: window) })
        }
    }

    @ViewBuilder private var blank: some View {
        Section("Blank Page") {
            Menu("Page Size") {
                ForEach(PDFCreationViewModel.blankSizes, id: \.name) { size in
                    Button(size.name) { model.width = size.width; model.height = size.height }
                }
            }
            TextField("Page Width", text: $model.width).accessibilityLabel("Page Width")
            TextField("Page Height", text: $model.height).accessibilityLabel("Page Height")
            Text("Points (1/72 inch).").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var clipboard: some View {
        Section("Clipboard") {
            Button("Paste from Clipboard") { model.capturePasteboard() }
            Text(model.pasteDescription ?? "Copy text, a PNG image or a PDF, then paste it here. The clipboard is read only when you click.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Format-specific selection controls shared by standalone and Batch Create.
@MainActor struct PDFCreationItemOptions: View {
    let item: PDFCreationViewModel.Item
    let currentItem: () -> PDFCreationViewModel.Item?
    let update: ((inout PDFCreationViewModel.Item) -> Void) -> Void
    let addImage: () -> Void

    var body: some View {
        switch item.format {
        case .pdf: option("Pages from \(item.name)", \.pages, prompt: "All pages, e.g. 3,1-2")
        case .tiff, .gif: option("Frames from \(item.name)", \.frames, prompt: "e.g. 1,2")
        case .pptx: option("Slides from \(item.name)", \.slides, prompt: "All slides, e.g. 2,1")
        case .xlsx: option("Sheets from \(item.name)", \.sheets, prompt: "All sheets, e.g. 1:A1:C10; 2:A1:B4")
        case .html: images
        default: EmptyView()
        }
    }

    private func option(_ label: String, _ path: WritableKeyPath<PDFCreationViewModel.Item, String>,
                        prompt: String) -> some View {
        TextField(label, text: Binding(get: { currentItem()?[keyPath: path] ?? "" },
                                       set: { value in update { $0[keyPath: path] = value } }),
                  prompt: Text(prompt))
            .accessibilityLabel(label)
    }

    @ViewBuilder private var images: some View {
        ForEach(item.images) { image in
            HStack {
                TextField("Reference for \(image.name)", text: Binding(
                    get: { currentItem()?.images.first { $0.id == image.id }?.identifier ?? "" },
                    set: { value in update { row in
                        if let index = row.images.firstIndex(where: { $0.id == image.id }) {
                            row.images[index].identifier = value
                        }
                    } }))
                    .accessibilityLabel("Reference for \(image.name)")
                Button("Remove \(image.name)", systemImage: "minus.circle") {
                    update { $0.images.removeAll { $0.id == image.id } }
                }
                .labelStyle(.iconOnly)
            }
        }
        Button("Add Image for \(item.name)…", action: addImage)
            .help("Only images you choose here are available to the HTML; nearby files are never read.")
    }
}
