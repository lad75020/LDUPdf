import Foundation
import Observation
import SwiftUI

@MainActor @Observable final class PrintPreviewModel {
    var inputs: [BatchViewModel.Input]
    var copies = "1"
    var paper: PrintSettings.Paper = .letter
    var orientation: PrintSettings.Orientation = .portrait
    var pagesPerSheet: PrintSettings.PagesPerSheet = .one
    private(set) var busy = false
    private(set) var error: String?

    init(inputs: [BatchViewModel.Input]) {
        self.inputs = inputs
    }

    var settings: PrintSettings? {
        guard let count = Int(copies) else { return nil }
        return try? PrintSettings(copies: count, paper: paper, orientation: orientation, pagesPerSheet: pagesPerSheet)
    }

    func ordinals(for input: BatchViewModel.Input) throws -> [Int] {
        try PagesRangeInput.ordinals(input.range, count: input.pages.count)
    }

    var request: PrintRequest? {
        guard let settings else { return nil }
        return try? makeRequest(settings)
    }

    private func makeRequest(_ settings: PrintSettings) throws -> PrintRequest {
        var remaining = PrintLayout.maximumPages
        let selections = try inputs.map { input in
            let ordinals = try ordinals(for: input)
            guard ordinals.count <= remaining else { throw OperationError(code: .resourceLimit) }
            remaining -= ordinals.count
            return try PrintSelection(source: input.source, pageIDs: ordinals.map { input.pages[$0] })
        }
        return try PrintRequest(selections: selections, settings: settings)
    }

    func move(_ index: Int, by offset: Int) {
        guard inputs.indices.contains(index), inputs.indices.contains(index + offset) else { return }
        inputs.swapAt(index, index + offset)
    }

    func addInput(in window: ReaderWindowState) async {
        guard !busy, inputs.count < BatchValueAdmission.maximumInputs else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            guard var input = try await window.chooseBatchInput() else { return }
            guard !inputs.contains(where: { $0.source.sessionID == input.source.sessionID }) else {
                error = "This PDF is already in the print order."
                return
            }
            guard window.isPrintable(input) else {
                error = "Printing is unavailable for this PDF."
                return
            }
            input.range = input.pages.count == 1 ? "1" : "1-\(input.pages.count)"
            inputs.append(input)
        } catch {
            window.show(error)
            self.error = ReaderWindowState.message(for: error)
        }
    }

    func review(in window: ReaderWindowState) async {
        guard !busy, window.canUseBatchPanels, let request, let nativeWindow = window.nativeWindow else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            let coordinator = try PrintCoordinator(application: window.application, window: nativeWindow)
            let outcome = try await coordinator.print(request) {
                guard window.printPreview === self, window.nativeWindow === nativeWindow, nativeWindow.isVisible,
                      self.inputs.allSatisfy({ window.isPrintable($0) }) else {
                    throw OperationError(code: .revisionConflict)
                }
            }
            switch outcome {
            case .cancelledBeforeHandoff:
                window.finishPrintPreview("Cancelled before submission")
            case .accepted(_, let cancellationRequested):
                window.finishPrintPreview(cancellationRequested
                    ? "Submitted to macOS before cancellation" : "Submitted to macOS")
            case .unconfirmedAfterHandoff:
                window.finishPrintPreview("Submission could not be confirmed")
            }
        } catch {
            window.show(error)
            self.error = (error as? OperationError)?.code == .revisionConflict
                ? "A selected PDF changed. Reopen Print Preview to select its current pages."
                : ReaderWindowState.message(for: error)
        }
    }
}

@MainActor struct PrintPreviewView: View {
    @Bindable var model: PrintPreviewModel
    let window: ReaderWindowState

    private var canConfigure: Bool { !model.busy && !window.application.isBusy }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Print Preview").font(.title2).accessibilityAddTraits(.isHeader)
                    HStack {
                        Text("Document Order").font(.headline)
                        Text("\(model.inputs.count)")
                            .accessibilityLabel("Document count")
                            .accessibilityValue(String(model.inputs.count))
                            .accessibilityIdentifier("print.documentCount")
                        Spacer()
                        Button("Add PDFs…") { Task { await model.addInput(in: window) } }
                            .disabled(!window.canUseBatchPanels || model.inputs.count >= BatchValueAdmission.maximumInputs)
                    }
                    ForEach($model.inputs) { $input in
                        inputRow($input)
                    }
                    Divider()
                    settings
                    summary
                    if let error = model.error { Text(error).foregroundStyle(.red) }
                }
                .disabled(!canConfigure)
                .frame(maxWidth: 720, alignment: .leading)
                .padding(24)
                .frame(maxWidth: .infinity)
            }
            Divider()
            HStack {
                if model.busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel Preview") { window.finishPrintPreview("Cancelled before submission") }
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.busy)
                Button("Review Sheets…") { Task { await model.review(in: window) } }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canConfigure || !window.canUseBatchPanels || model.request == nil)
            }
            .padding(12)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("print.preview")
    }

    private func inputRow(_ input: Binding<BatchViewModel.Input>) -> some View {
        let source = input.wrappedValue
        let index = model.inputs.firstIndex { $0.id == source.id }
        return HStack {
            Text(source.name)
            Spacer()
            Text("Page Range").accessibilityHidden(true)
            TextField("Page Range", text: input.range)
                .accessibilityLabel("Page Range")
                .frame(width: 140)
            Button {
                if let index { model.move(index, by: -1) }
            } label: { Image(systemName: "arrow.up") }
                .accessibilityLabel("Move \(source.name) earlier")
                .disabled(index == model.inputs.indices.first)
            Button {
                if let index { model.move(index, by: 1) }
            } label: { Image(systemName: "arrow.down") }
                .accessibilityLabel("Move \(source.name) later")
                .disabled(index == model.inputs.indices.last)
            Button {
                model.inputs.removeAll { $0.id == source.id }
            } label: { Image(systemName: "minus.circle") }
                .accessibilityLabel("Remove \(source.name) from print preview")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("print.document." + source.name)
    }

    private var settings: some View {
        HStack {
            Text("Copies").accessibilityHidden(true)
            TextField("Copies", text: $model.copies)
                .accessibilityLabel("Copies")
                .frame(width: 48)
            Picker("Paper Size", selection: $model.paper) {
                Text("A4").tag(PrintSettings.Paper.a4)
                Text("A3").tag(PrintSettings.Paper.a3)
                Text("US Letter").tag(PrintSettings.Paper.letter)
                Text("US Legal").tag(PrintSettings.Paper.legal)
            }
            .accessibilityIdentifier("print.paper")
            Picker("Orientation", selection: $model.orientation) {
                Text("Portrait").tag(PrintSettings.Orientation.portrait)
                Text("Landscape").tag(PrintSettings.Orientation.landscape)
            }
            .accessibilityIdentifier("print.orientation")
            Picker("Pages per Sheet", selection: $model.pagesPerSheet) {
                ForEach([PrintSettings.PagesPerSheet.one, .two, .four, .six, .nine, .sixteen], id: \.self) { count in
                    Text(String(count.rawValue)).tag(count)
                }
            }
            .accessibilityIdentifier("print.pagesPerSheet")
        }
        .pickerStyle(.menu)
    }

    private var summary: some View {
        let names = model.inputs.map(\.name).joined(separator: ", ")
        let pages = model.inputs.map { input in
            let pageNumbers = (try? model.ordinals(for: input)).map { ordinals in
                ordinals.map { String($0 + 1) }.joined(separator: ", ")
            } ?? "Invalid range"
            return "\(input.name): \(pageNumbers)"
        }.joined(separator: "; ")
        return VStack(alignment: .leading, spacing: 4) {
            Text("Selected Documents").font(.headline)
            summaryText(names, id: "print.previewDocuments")
            summaryText(pages, id: "print.previewPages")
            if let settings = model.settings {
                summaryText("\(settings.copies) copies, \(PrintLayout(settings: settings).paperLabel), "
                            + "\(settings.orientation.rawValue.capitalized), \(settings.pagesPerSheet.rawValue) pages per sheet",
                            id: "print.previewSettings")
            }
            if model.request == nil {
                Text("Select PDFs, enter distinct pages (such as 2-4 or 5, 1), and choose 1–999 copies. "
                     + "A print job supports up to \(PrintLayout.maximumPages) selected pages.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func summaryText(_ value: String, id: String) -> some View {
        Text(value).accessibilityValue(value).accessibilityIdentifier(id)
    }
}
