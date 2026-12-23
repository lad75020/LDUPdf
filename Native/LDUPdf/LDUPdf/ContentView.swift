import SwiftUI

/// The scene owns its window model; the App owns the shared service lifetime.
@MainActor struct ContentView: View {
    let application: ReaderApplicationState
    @State private var window: ReaderWindowState

    init(application: ReaderApplicationState) {
        self.application = application
        _window = State(initialValue: ReaderWindowState(application: application))
    }
    var body: some View { ReaderWindowContent(window: window) }
}

/// Injected window state; also usable by the existing native capture approach.
@MainActor struct ReaderWindowContent: View {
    @Bindable var window: ReaderWindowState
    @State private var sidebarVisibility: NavigationSplitViewVisibility = .all
    private var application: ReaderApplicationState { window.application }
    var body: some View {
        HStack(spacing: 0) {
        VStack(spacing: 0) {
            if !window.documents.isEmpty && !window.batch.visible && window.printPreview == nil {
                HStack {
                    tabs
                    Button("Print Preview…") { window.showPrintPreview() }
                        .disabled(!window.canShowPrintPreview)
                        .padding(.trailing, 8)
                }
                Divider()
            }
            if let printPreview = window.printPreview {
                PrintPreviewView(model: printPreview, window: window)
            } else if window.batch.visible {
                BatchView(model: window.batch, window: window)
            } else if window.opening {
                ProgressView("Opening selected PDF…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if window.selectionFailed {
                failure(window.errorMessage ?? "The selected PDF could not be read.")
            } else if window.pages.comparing {
                ComparisonView(window: window, model: window.comparison)
            } else if let document = window.active {
                if document.loadState == .failed || document.model.presentation.isLocked {
                    failure(window.errorMessage ?? document.errorMessage ?? document.status)
                    if !window.pages.outcomes.isEmpty {
                        ScrollView {
                            Text(window.pages.outcomes.joined(separator: "\n"))
                                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 150).padding()
                        .accessibilityLabel("Completed page operation results")
                        .accessibilityIdentifier("pages.terminalOutcomes")
                    }
                } else {
                    NavigationSplitView(columnVisibility: $sidebarVisibility) {
                        ReaderSidebar(state: document)
                            .navigationSplitViewColumnWidth(min: 230, ideal: 260, max: 340)
                    } detail: {
                        // Tab switching never retires display state. The window's
                        // open/mutation/close paths explicitly own its lifecycle.
                        HStack(spacing: 0) {
                            VStack(spacing: 0) {
                                SecurityView(window: window, reader: document, model: window.security)
                                Divider()
                                ReaderView(state: document, managesDisplayLifetime: false,
                                           commandError: window.errorMessage, security: window.security)
                            }
                            if document.forms.visible {
                                Divider()
                                FormsView(reader: document)
                            }
                            if window.pages.visible {
                                Divider()
                                PagesView(window: window, model: window.pages, reader: document)
                            }
                            if document.review.visible {
                                Divider()
                                ReviewView(reader: document,
                                    selectAttachment: { await window.chooseReviewAttachment() },
                                    selectExport: { await window.chooseReviewExport($0) })
                            }
                            if document.editor.visible {
                                Divider()
                                EditorView(reader: document,
                                    selectResource: { await window.chooseEditorResource($0) },
                                    selectExtraction: { await window.chooseEditorExtraction($0) })
                            }
                        }
                    }
                    .id(document.model.snapshot.sessionID)
                }
            } else { welcome }
            if !window.selectionFailed, window.active == nil, let error = window.errorMessage {
                Text(error).foregroundStyle(.red).textSelection(.enabled).padding(8)
                    .accessibilityIdentifier("reader.error").accessibilityValue(error)
            }
            if window.savedCopy {
                Text("Saved copy").padding(6)
                    .accessibilityIdentifier("reader.saveStatus").accessibilityValue("Saved copy")
            }
            if let status = window.printStatus {
                Text(status).padding(6)
                    .accessibilityValue(status).accessibilityIdentifier("print.status")
            }
            if application.requiresRecovery {
                Button("Recover Worker") { window.recover() }.disabled(application.isBusy)
                    .padding(8).help("Recover explicitly without replaying the failed action")
            }
        }
            if window.printPreview != nil {
                EmptyView()
            } else if window.creation.visible {
                Divider()
                ConvertView(window: window, model: window.creation)
            } else if window.conversion.operation.visible {
                Divider()
                ExportView(window: window, model: window.conversion)
            } else if window.ocr.operation.visible {
                Divider()
                OCRView(window: window, model: window.ocr)
            }
        }
        // Reader (740), sidebar (230) and inspector (380) must fit together;
        // otherwise the native form and its buttons extend outside the window.
        .frame(minWidth: ((window.active?.editor.visible == true || window.active?.review.visible == true || window.active?.forms.visible == true || window.pages.visible) ? 1360 : 1020)
                          + (window.creation.visible || window.conversion.operation.visible || window.ocr.operation.visible ? 380 : 0), minHeight: 520)
        .navigationTitle(window.active?.title ?? "LDUPdf")
        .background(ReaderWindowBridge(state: window).frame(width: 0, height: 0))
        .focusedSceneValue(\.readerWindow, window)
        .toolbar {
            ToolbarItem {
                Button("Open…", systemImage: "folder") { window.openPanel() }.disabled(!window.canOpen)
            }
            ToolbarItem {
                Button("Batch…", systemImage: "square.stack") { window.showBatch() }
                    .accessibilityLabel("Batch…")
                    .disabled(!window.canShowBatch)
            }
            ToolbarItem {
                Button("Edit Text", systemImage: "pencil") { window.showEditor() }
                    .disabled(application.isBusy || window.active?.canRead != true)
            }
            ToolbarItem {
                Button("Review", systemImage: "text.bubble") { window.showReview() }
                    .disabled(application.isBusy || window.active?.canRead != true)
            }
            ToolbarItem {
                Button("Forms…", systemImage: "list.bullet.rectangle") { window.showForms() }
                    .disabled(application.isBusy || window.active?.canRead != true || window.active?.commandsBlocked == true)
            }
            ToolbarItem {
                Button("Organize", systemImage: "square.grid.2x2") { window.showOrganizer() }
                    .disabled(application.isBusy || window.active?.canRead != true)
            }
            ToolbarItem {
                Button("Compare", systemImage: "doc.on.doc") { window.showComparison() }
                    .disabled(application.isBusy || window.active?.canRead != true)
            }
            ToolbarItem {
                Button("Create PDF…", systemImage: "doc.badge.plus") { window.showCreation() }
                    .disabled(!window.canCreate)
            }
            ToolbarItem {
                Button("Export…", systemImage: "square.and.arrow.up") { window.showExport() }.disabled(!window.canConvert)
            }
            ToolbarItem {
                Button("OCR…", systemImage: "text.viewfinder") { window.showOCR() }.disabled(!window.canConvert)
            }
            ToolbarItem {
                Button("Save New Copy…", systemImage: "square.and.arrow.down") { window.save() }.disabled(!window.canSave)
            }
        }
        .sheet(isPresented: Binding(get: { window.passwordPrompt }, set: { if !$0 { window.cancelPassword() } })) {
            ReaderLockedPrompt { window.cancelPassword() }
        }
    }
    private var tabs: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(window.documents, id: \.model.snapshot.sessionID) { document in
                    Button { window.select(document) } label: {
                        HStack(spacing: 5) {
                            Text(document.title)
                            if document.model.snapshot.dirty { Image(systemName: "circle.fill").font(.system(size: 5)).accessibilityHidden(true) }
                        }
                    }
                    .accessibilityLabel(document.title)
                    .accessibilityValue(window.activeID == document.model.snapshot.sessionID ? "1" : "0")
                    .accessibilityAddTraits(window.activeID == document.model.snapshot.sessionID ? .isSelected : [])
                    .disabled(application.isBusy)
                }
            }.padding(8)
        }
    }
    private var welcome: some View {
        VStack(spacing: 14) {
            Image(systemName: "doc.text.magnifyingglass").font(.largeTitle).accessibilityHidden(true)
            Text("LDUPdf Reader").font(.title).accessibilityIdentifier("reader.title")
            Text(application.startupError ?? "Open a PDF to read, edit supported content and save a new copy.")
                .foregroundStyle(.secondary).accessibilityIdentifier("reader.availability")
            Button("Open PDF…") { window.openPanel() }.disabled(!window.canOpen)
        }
        .padding(32).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private func failure(_ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle").font(.largeTitle).accessibilityHidden(true)
            Text(message).textSelection(.enabled)
                .accessibilityIdentifier("reader.error").accessibilityValue(message)
            Text(window.selectionFailed ? "No document displayed" : (window.active?.status ?? "No document displayed"))
                .accessibilityIdentifier("reader.status")
                .accessibilityValue(window.selectionFailed ? "No document displayed" : (window.active?.status ?? "No document displayed"))
            HStack {
                Button("Choose Another File") { window.openPanel() }.disabled(!window.canOpen)
                Button("Cancel", role: .cancel) { window.dismissFailure() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

@MainActor private struct ReaderLockedPrompt: View {
    @State private var password = ""
    @FocusState private var focused: Bool
    let cancel: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Locked PDF").font(.headline)
            Text("Password-protected reader display is not supported by this profile. No password will be submitted or saved.")
            SecureField("Password", text: $password).accessibilityLabel("Password").focused($focused)
            HStack { Spacer(); Button("Cancel", role: .cancel) { password = ""; cancel() }.keyboardShortcut(.cancelAction) }
        }.padding(24).frame(width: 400).defaultFocus($focused, true)
    }
}
