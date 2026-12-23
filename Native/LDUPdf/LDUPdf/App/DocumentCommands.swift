import AppKit
import SwiftUI

extension FocusedValues {
    @Entry var readerWindow: ReaderWindowState? = nil
}

@MainActor struct DocumentCommands: Commands {
    let application: ReaderApplicationState
    @FocusedValue(\.readerWindow) private var window
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Window") { openWindow(id: "reader") }.keyboardShortcut("n")
                .disabled(application.isBusy)
            Button("Open…") {
                if let window = visibleWindow { window.openPanel() }
                else { application.requestWindow(.openPanel); openWindow(id: "reader") }
            }.keyboardShortcut("o")
                .disabled(!canOpen)
            Button("Create PDF…") { visibleWindow?.showCreation() }.keyboardShortcut("n", modifiers: [.command, .option])
                .disabled(visibleWindow?.canCreate != true)
            Menu("Open Recent") {
                ForEach(application.recentURLs, id: \.self) { url in
                    Button(url.lastPathComponent) {
                        if let window = visibleWindow { window.openRecent(url) }
                        else { application.requestWindow(.recent(url)); openWindow(id: "reader") }
                    }
                    .disabled(!canOpen)
                }
            }
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save") { window?.save() }.keyboardShortcut("s")
                .disabled(window?.canSave != true)
            Button("Save As…") { window?.save() }.keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(window?.canSave != true)
            Button("Export…") { visibleWindow?.showExport() }.disabled(visibleWindow?.canConvert != true)
            Button("Batch…") { visibleWindow?.showBatch() }
                .keyboardShortcut("b", modifiers: [.command, .option])
                .disabled(visibleWindow?.canShowBatch != true)
            Button("Close Document") { window?.closeActive() }.keyboardShortcut("w")
                .disabled(window?.active == nil || application.isBusy)
        }
        CommandGroup(replacing: .printItem) {
            Button("Print Preview…") { visibleWindow?.showPrintPreview() }
                .keyboardShortcut("p")
                .disabled(visibleWindow?.canShowPrintPreview != true && visibleWindow?.canPrintBatch != true)
        }
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") { performHistory(redo: false) }.keyboardShortcut("z")
                .disabled(!canHistory(redo: false))
            Button("Redo") { performHistory(redo: true) }.keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!canHistory(redo: true))
        }
        CommandGroup(after: .textEditing) {
            Button("Edit Text") { window?.showEditor() }.keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(window?.active?.canRead != true || application.isBusy)
            Button("Review") { window?.showReview() }.keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(window?.active?.canRead != true || application.isBusy)
            Button("Forms…") { window?.showForms() }
                .disabled(window?.active?.canRead != true || window?.active?.commandsBlocked == true || application.isBusy)
            Button("Organize") { visibleWindow?.showOrganizer() }.keyboardShortcut("o", modifiers: [.command, .option])
                .disabled(visibleWindow?.active?.canRead != true || application.isBusy)
            Button("Compare") { visibleWindow?.showComparison() }.keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(visibleWindow?.active?.canRead != true || application.isBusy)
            Button("Find…") { window?.find() }.keyboardShortcut("f")
                .disabled(window?.active?.canSearch != true || application.isBusy)
        }
    }
    private var visibleWindow: ReaderWindowState? {
        guard let window, window.nativeWindow?.isVisible == true else { return nil }
        return window
    }
    private var fieldEditor: NSTextView? {
        guard let text = NSApp.keyWindow?.firstResponder as? NSTextView, text.isEditable else { return nil }
        return text
    }
    private var canOpen: Bool {
        if let window = visibleWindow { return window.canOpen }
        return application.service != nil && !application.isBusy && !application.requiresRecovery
    }
    private func canHistory(redo: Bool) -> Bool {
        _ = window?.editHistoryVersion // Native text/undo notifications invalidate menu validation.
        if let fieldEditor { return redo ? fieldEditor.undoManager?.canRedo == true : fieldEditor.undoManager?.canUndo == true }
        guard !application.isBusy, let state = window?.active else { return false }
        return redo ? state.canRedo : state.canUndo
    }
    private func performHistory(redo: Bool) {
        if let fieldEditor {
            // User-input editing keeps the native responder's own history.
            if redo { fieldEditor.undoManager?.redo() } else { fieldEditor.undoManager?.undo() }
        } else { window?.history(redo: redo) }
    }
}
