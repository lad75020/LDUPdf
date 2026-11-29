import SwiftUI

/// T029 creates one state per scene/tab with its shared service. This view owns
/// only reader controls; it installs no app commands, panels, recents or sidebar.
@MainActor struct ReaderView: View {
    @Bindable var state: ReaderDocumentState
    private let managesDisplayLifetime: Bool
    private let commandError: String?
    private let security: SecurityViewModel?

    /// The native capture harness supplies already-owned live state and disables
    /// lifecycle loading; ordinary product construction uses the default.
    init(state: ReaderDocumentState, managesDisplayLifetime: Bool = true, commandError: String? = nil,
         security: SecurityViewModel? = nil) {
        self.state = state
        self.managesDisplayLifetime = managesDisplayLifetime
        self.commandError = commandError
        self.security = security
    }
    @State private var pageInput = ""
    @State private var zoomInput = ""
    @FocusState private var focus: Control?
    private enum Control: Hashable { case page, zoom, search, document }

    var body: some View {
        VStack(spacing: 0) {
            controls
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            statusBar
        }
        .frame(minWidth: 740, minHeight: 420)
        .defaultFocus($focus, .document)
        .navigationTitle(state.title)
        .task(id: state.model.snapshot.currentRevisionID) { if managesDisplayLifetime { await state.loadPresentation() } }
        .onChange(of: state.pageString) { _, value in pageInput = value }
        .onChange(of: state.zoomString) { _, value in zoomInput = value }
        .onChange(of: state.model.snapshot.currentRevisionID) { state.editor.invalidateSelection(); state.review.invalidateSelection() }
        .onChange(of: state.model.snapshot.permissionSnapshot) { state.editor.invalidateSelection(); state.review.invalidateSelection() }
        .onChange(of: state.model.presentation.isClosed) { _, closed in if closed { state.cancelPresentation() } }
        .onChange(of: state.loadState) { _, value in
            if (value == .rendering || value == .readable || value == .cancelled || value == .failed),
               state.model.presentation.focus != .search { focus = .document }
        }
        .onChange(of: state.documentFocusRequest) { focus = .document }
        .background(ReaderSearchFocusBridge(request: state.model.presentation.focus == .search ? state.searchFocusRequest : 0)
            .frame(width: 0, height: 0))
        .onChange(of: state.errorMessage) { _, value in
            if value != nil { pageInput = state.pageString; zoomInput = state.zoomString; focus = .document }
        }
        .onDisappear { if managesDisplayLifetime { state.cancelPresentation() } }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                TextField("Page", text: $pageInput)
                    .accessibilityLabel("Page").frame(width: 52)
                    .focused($focus, equals: .page)
                    .onSubmit { Task { await state.jump(to: pageInput); pageInput = state.pageString } }
                    .help("Jump to a page by number")
                Text("of \(state.pageCountString)")
                    .accessibilityIdentifier("reader.pageCount")
                    .accessibilityValue(state.pageCountString)
                    .foregroundStyle(.secondary)
                TextField("Zoom", text: $zoomInput)
                    .accessibilityLabel("Zoom").frame(width: 68)
                    .focused($focus, equals: .zoom)
                    .onSubmit { Task { await state.setZoom(zoomInput); zoomInput = state.zoomString } }
                    .help("Set the display zoom, for example 150%")
                viewButton("Fit Page", symbol: "arrow.up.left.and.arrow.down.right", selected: state.model.viewState.fit == .page) {
                    await state.setView(fit: .page)
                }
                viewButton("Fit Width", symbol: "arrow.left.and.right", selected: state.model.viewState.fit == .width) {
                    await state.setView(fit: .width)
                }
                Spacer(minLength: 0)
                viewButton("Light", symbol: "sun.max", selected: state.model.viewState.appearance == .light) {
                    await state.setView(appearance: .light)
                }
                viewButton("Dark", symbol: "moon", selected: state.model.viewState.appearance == .dark) {
                    await state.setView(appearance: .dark)
                }
            }
            .disabled(!state.canRead || state.commandsBlocked)
            HStack(spacing: 10) {
                viewButton("Single Page", symbol: "doc", selected: state.model.viewState.display == .singlePage) {
                    await state.setView(display: .singlePage)
                }
                viewButton("Continuous", symbol: "rectangle.split.1x2", selected: state.model.viewState.display == .continuous) {
                    await state.setView(display: .continuous)
                }
                viewButton("Two Pages", symbol: "book", selected: state.model.viewState.display == .twoUp) {
                    await state.setView(display: .twoUp)
                }
                Divider().frame(height: 20)
                ReaderSearchField(text: $state.searchText, submit: { Task { await state.search(state.searchText) } })
                    .frame(minWidth: 140, maxWidth: 260)
                    .disabled(!state.canSearch || state.commandsBlocked)
                Button { Task { await state.stepSearch(-1) } } label: { Image(systemName: "chevron.up") }
                    .accessibilityLabel("Previous Result").help("Previous Result")
                    .disabled(!state.canStepPrevious || state.commandsBlocked)
                Button { Task { await state.stepSearch(1) } } label: { Image(systemName: "chevron.down") }
                    .accessibilityLabel("Next Result").help("Next Result")
                    .disabled(!state.canStepNext || state.commandsBlocked)
                Text(state.searchPosition).monospacedDigit()
                    .accessibilityIdentifier("reader.searchPosition").accessibilityValue(state.searchPosition)
                Spacer(minLength: 0)
            }
        }
        .padding(10)
        .background(.bar)
        .onAppear { pageInput = state.pageString; zoomInput = state.zoomString }
    }

    @ViewBuilder private var content: some View {
        if let payload = state.displayPayload, state.canRead {
            let displayID = state.presentationID
            let source = SecurityViewModel.Source(state)
            let visibleMarks = source == security?.source ? (security?.marks ?? []) : []
            let captureMark = source != nil && source == security?.source && security?.marking == true && !state.commandsBlocked
            PDFSnapshotView(snapshot: payload, viewState: state.model.viewState,
                selectedPageID: state.selectedPageID, selectedMatch: state.selectedMatch,
                renderPage: { try await state.renderPage($0) },
                onPage: { if state.presentationID == displayID { state.observedPage($0) } },
                onMeasurement: { if state.presentationID == displayID { state.record($0, session: payload.sessionID, revision: payload.revisionID) } },
                onError: { if state.presentationID == displayID { state.displayFailed($0, session: payload.sessionID, revision: payload.revisionID) } },
                editorSelection: state.editor.visible ? (state.editor.selection?.token ?? state.editor.selectedImportedPresentation?.selector.token) : nil,
                onEditorHit: (state.editor.visible || (state.review.visible && state.review.capturePagePoints)) ? { page, point in
                    guard state.presentationID == displayID, !state.commandsBlocked else { return }
                    if state.review.visible {
                        state.review.appendPagePoint(point, page: page, reader: state)
                    } else {
                        state.observedPage(page)
                        Task { await state.editor.hit(reader: state, page: page, point: point) }
                    }
                } : nil,
                redactionMarks: visibleMarks,
                onRedactionMark: captureMark ? { page, bounds in
                    guard state.presentationID == displayID, !state.commandsBlocked,
                          let source, SecurityViewModel.Source(state) == source else { return }
                    security?.add(bounds, page: page, source: source)
                } : nil)
                .id(displayID)
                .focusable().focused($focus, equals: .document)
        } else {
            VStack(spacing: 12) {
                Image(systemName: state.model.presentation.isLocked ? "lock.doc" : "doc.richtext")
                    .font(.largeTitle).foregroundStyle(.secondary).accessibilityHidden(true)
                Text(state.status)
                if state.loadState == .loading {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { state.cancelPresentation() }
                } else if !state.model.presentation.isClosed && !state.model.presentation.isLocked {
                    Button("Reload Display") { Task { await state.loadPresentation() } }
                        .disabled(state.commandsBlocked)
                }
            }
            .focusable().focused($focus, equals: .document)
        }
    }

    private var statusBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let error = commandError ?? state.errorMessage {
                Text(error).foregroundStyle(.red).textSelection(.enabled)
                    .accessibilityIdentifier("reader.error").accessibilityValue(error)
            }
            HStack {
                Text(state.status).accessibilityIdentifier("reader.status").accessibilityValue(state.status)
                if state.model.presentation.isBusy || state.forms.applyInProgress {
                    ProgressView().controlSize(.mini)
                    if !state.forms.applyInProgress || state.forms.canCancelApply {
                        Button("Cancel Action") {
                            state.cancelCurrentAction()
                        }
                            .disabled(state.model.presentation.cancellationRequested || state.forms.applyCancellationRequested)
                            .accessibilityIdentifier("reader.cancelAction")
                            .help("Request cancellation and wait for the active action to finish")
                    }
                }
                Spacer()
                Text(state.model.snapshot.dirty ? "Unsaved changes" : "Unchanged")
                    .accessibilityIdentifier("reader.dirty")
                    .accessibilityValue(state.model.snapshot.dirty ? "Unsaved changes" : "Unchanged")
            }
            .foregroundStyle(.secondary)
        }
        .font(.callout).padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func viewButton(_ title: String, symbol: String, selected: Bool,
                            action: @escaping @MainActor () async -> Void) -> some View {
        Button { Task { await action() } } label: { Label(title, systemImage: symbol).labelStyle(.iconOnly) }
            .accessibilityLabel(title).accessibilityValue(selected ? "1" : "0")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help(title).tint(selected ? Color.accentColor : Color.secondary)
            .disabled(!state.canRead || state.commandsBlocked)
    }
}
