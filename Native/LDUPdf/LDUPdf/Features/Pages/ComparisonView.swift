import SwiftUI
import Observation

@MainActor @Observable final class ComparisonViewModel {
    var leftID: SessionID? { didSet { invalidate() } }
    var rightID: SessionID? { didSet { invalidate() } }
    private(set) var result: CompareResult?
    private(set) var sourcesLabel = ""
    private(set) var alignmentLabel = ""
    private(set) var error: String?
    private(set) var busy = false
    private(set) var cancelling = false
    var selectedRow = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    static let limitations = "Heuristic page, text and rendering comparison; not semantic equivalence."

    func invalidate() { result = nil; alignmentLabel = ""; sourcesLabel = ""; error = nil; selectedRow = 0 }
    func show(window: ReaderWindowState) {
        let documents = window.pagesDocuments
        leftID = documents.first?.model.snapshot.sessionID
        rightID = window.active?.model.snapshot.sessionID ?? documents.last?.model.snapshot.sessionID
        invalidate()
    }
    func cancel() { cancelling = true; task?.cancel() }
    func close(window: ReaderWindowState) {
        guard !busy else { cancel(); return }
        invalidate(); window.pages.comparing = false
        window.active?.restoreDocumentFocus()
    }
    func run(window: ReaderWindowState) {
        guard !busy, !window.application.requiresRecovery, let service = window.application.service,
              let left = window.pagesDocuments.first(where: { $0.model.snapshot.sessionID == leftID }),
              let right = window.pagesDocuments.first(where: { $0.model.snapshot.sessionID == rightID }),
              left.canRead, right.canRead,
              let lrev = left.model.snapshot.currentRevisionID, let rrev = right.model.snapshot.currentRevisionID,
              window.application.beginCommand() else { return }
        invalidate(); busy = true; cancelling = false
        let l = left.model.snapshot, r = right.model.snapshot
        task = Task { @MainActor in
            defer { busy = false; cancelling = false; task = nil; window.application.admission.end() }
            do {
                let lb = OperationSourceBinding(sessionID: l.sessionID, revisionID: lrev)
                let rb = OperationSourceBinding(sessionID: r.sessionID, revisionID: rrev)
                let id = UUID()
                let request = OperationRequest(operationID: id, sessionID: l.sessionID, expectedRevisionID: lrev,
                    command: .compare(left: lb, right: rb, alignment: .pageTextRenderHeuristic), idempotencyKey: id,
                    additionalSources: lb == rb ? [] : [rb])
                let value = try await service.compare(request)
                try Task.checkCancellation()
                guard left.model.snapshot == l, right.model.snapshot == r,
                      leftID == l.sessionID, rightID == r.sessionID,
                      window.pages.comparing else { throw OperationError(code: .revisionConflict) }
                result = value; sourcesLabel = left.title + " ↔ " + right.title
                alignmentLabel = value.pages.map { row in
                    let a = row.leftPageID.flatMap { id in value.left.pages.firstIndex { $0.pageID == id } }.map { String($0 + 1) } ?? "—"
                    let b = row.rightPageID.flatMap { id in value.right.pages.firstIndex { $0.pageID == id } }.map { String($0 + 1) } ?? "—"
                    return a + " ↔ " + b + ": " + row.kind.rawValue
                }.joined(separator: "\n")
            } catch {
                if error is CancellationError || (error as? OperationError)?.code == .cancelled {
                    self.error = "Comparison cancelled. Neither document was changed."
                } else {
                    self.error = ReaderWindowState.message(for: error); window.application.recordFailure(error)
                }
            }
        }
    }
    func revisionsChanged(window: ReaderWindowState) {
        guard let result else { return }
        for source in [result.left, result.right] {
            let document = window.pagesDocuments.first { $0.model.snapshot.sessionID == source.binding.sessionID }
            guard document?.model.snapshot.currentRevisionID == source.binding.revisionID else { invalidate(); return }
        }
    }
}

private struct ComparisonRow: Identifiable {
    let index: Int
    let page: ComparePageAlignment
    var id: String {
        (page.leftPageID?.rawValue.uuidString ?? "—") + ":" + (page.rightPageID?.rawValue.uuidString ?? "—")
    }
}

@MainActor struct ComparisonView: View {
    let window: ReaderWindowState
    @Bindable var model: ComparisonViewModel
    private var revisions: [RevisionID] { window.pagesDocuments.compactMap { $0.model.snapshot.currentRevisionID } }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Compare PDFs").font(.title2)
                Spacer()
                Button("Close Comparison") { model.close(window: window) }.disabled(model.busy)
            }
            HStack {
                documentPicker("Left Document", $model.leftID)
                documentPicker("Right Document", $model.rightID)
                Button("Run Comparison") { model.run(window: window) }
                    .disabled(model.busy || window.application.isBusy || window.application.requiresRecovery || model.leftID == nil || model.rightID == nil)
                if model.busy {
                    ProgressView().controlSize(.small)
                    Button(model.cancelling ? "Cancelling…" : "Cancel Comparison") { model.cancel() }.disabled(model.cancelling)
                }
            }
            Text(ComparisonViewModel.limitations).textSelection(.enabled)
                .accessibilityIdentifier("compare.limitations").accessibilityValue(ComparisonViewModel.limitations)
            Text("Page matching can be ambiguous. Text extraction and sampled appearance do not cover all content or prove semantic equivalence. Orange regions are worker-reported PDF regions; they may cover a whole changed page. No output is written.")
                .font(.callout).foregroundStyle(.secondary)
            if let error = model.error { Text(error).foregroundStyle(.red).textSelection(.enabled).accessibilityIdentifier("compare.error").accessibilityValue(error) }
            if let result = model.result {
                Text(model.sourcesLabel).accessibilityIdentifier("compare.sources").accessibilityValue(model.sourcesLabel)
                HSplitView {
                    ScrollView {
                        VStack(alignment: .leading) {
                            // Preserve the complete literal alignment for keyboard,
                            // copy and AX inspection, independent of the selected row.
                            Text(model.alignmentLabel).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                                .accessibilityIdentifier("compare.alignment").accessibilityValue(model.alignmentLabel)
                            Picker("Alignment Row", selection: $model.selectedRow) {
                                ForEach(result.pages.enumerated().map { ComparisonRow(index: $0.offset, page: $0.element) }) { row in
                                    Text("\(row.index + 1): \(row.page.kind.rawValue)").tag(row.index)
                                }
                            }.pickerStyle(.menu)
                            HStack {
                                Button("Previous Difference") { step(-1, result: result) }
                                    .disabled(previous(result) == nil).keyboardShortcut(.upArrow, modifiers: [.option])
                                Button("Next Difference") { step(1, result: result) }
                                    .disabled(next(result) == nil).keyboardShortcut(.downArrow, modifiers: [.option])
                            }
                        }.padding(8)
                    }.frame(minWidth: 240, idealWidth: 280, maxWidth: 360)
                    if result.pages.indices.contains(model.selectedRow) { pair(result.pages[model.selectedRow], result: result) }
                }
            } else if !model.busy {
                ContentUnavailableView("Choose Two Open PDFs", systemImage: "doc.on.doc", description: Text("Run a read-only comparison of their current working revisions."))
            }
            Spacer(minLength: 0)
        }
        .padding(16).frame(minWidth: 900, minHeight: 460)
        .onChange(of: revisions) { model.revisionsChanged(window: window) }
        .onDisappear { if model.busy { model.cancel() } }
    }
    private func documentPicker(_ title: String, _ selection: Binding<SessionID?>) -> some View {
        Picker(title, selection: selection) {
            Text("Choose PDF").tag(Optional<SessionID>.none)
            ForEach(window.pagesDocuments, id: \.model.snapshot.sessionID) { document in
                Text(document.title).tag(Optional(document.model.snapshot.sessionID))
            }
        }.pickerStyle(.menu).accessibilityLabel(title).disabled(model.busy)
    }
    private func pair(_ row: ComparePageAlignment, result: CompareResult) -> some View {
        HStack(alignment: .top, spacing: 16) {
            side("Left", source: result.left, pageID: row.leftPageID, bounds: row.leftBounds, absence: "No left page — inserted on the right")
            Divider()
            side("Right", source: result.right, pageID: row.rightPageID, bounds: row.rightBounds, absence: "No right page — deleted from the left")
        }.padding(8)
    }
    private func side(_ title: String, source: CompareSource, pageID: PageID?, bounds: [PDFRect], absence: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let pageID, let index = source.pages.firstIndex(where: { $0.pageID == pageID }) {
                Text("\(title) page \(index + 1)").font(.headline)
                ComparisonPageTile(source: source, page: source.pages[index], bounds: bounds, window: window)
                    .id(source.binding.revisionID.rawValue.uuidString + pageID.rawValue.uuidString)
            } else {
                Text(absence).font(.headline).frame(maxWidth: .infinity, minHeight: 240)
            }
        }.frame(maxWidth: .infinity)
    }
    private func previous(_ result: CompareResult) -> Int? {
        result.pages.indices.last { $0 < model.selectedRow && result.pages[$0].kind != .unchanged }
    }
    private func next(_ result: CompareResult) -> Int? {
        result.pages.indices.first { $0 > model.selectedRow && result.pages[$0].kind != .unchanged }
    }
    private func step(_ direction: Int, result: CompareResult) {
        if let index = direction < 0 ? previous(result) : next(result) { model.selectedRow = index }
    }
}
