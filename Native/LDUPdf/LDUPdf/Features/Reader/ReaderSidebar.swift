import AppKit
import SwiftUI

@MainActor struct ReaderSidebar: View {
    @Bindable var state: ReaderDocumentState
    @State private var editor: BookmarkEditor?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("PDF Bookmarks").font(.headline).padding(.horizontal, 10)
            ReaderBookmarkOutline(state: state)
            HStack {
                Button { editor = BookmarkEditor(id: nil, name: "") } label: {
                    Label("Add Bookmark", systemImage: "plus")
                }
                .accessibilityLabel("Add Bookmark").help("Add Bookmark")
                .disabled(!state.canEditBookmarks)
                Button {
                    guard let item = state.bookmarks.first(where: { $0.id == state.selectedBookmarkID }) else { return }
                    editor = BookmarkEditor(id: item.id, name: item.title)
                } label: { Image(systemName: "pencil") }
                .accessibilityLabel("Rename Bookmark").help("Rename Bookmark")
                .disabled(!state.canEditBookmarks || state.selectedBookmarkID == nil)
                Button { Task { await state.removeSelectedBookmark() } } label: { Image(systemName: "minus") }
                    .accessibilityLabel("Remove Bookmark").help("Remove Bookmark")
                    .disabled(!state.canEditBookmarks || state.selectedBookmarkID == nil)
            }
            .padding(.horizontal, 8)
        }
        .padding(.vertical, 10)
        .sheet(item: $editor, onDismiss: { state.restoreDocumentFocus() }) { draft in
            BookmarkNameEditor(initialName: draft.name) { name in
                editor = nil
                Task { await state.commitBookmark(title: name, renaming: draft.bookmarkID) }
            } cancel: { editor = nil }
        }
    }
    private struct BookmarkEditor: Identifiable {
        let id = UUID()
        let bookmarkID: UUID?
        let name: String
        init(id: UUID?, name: String) { bookmarkID = id; self.name = name }
    }
}

@MainActor private struct BookmarkNameEditor: View {
    @State private var name: String
    @FocusState private var focused: Bool
    let commit: (String) -> Void
    let cancel: () -> Void
    init(initialName: String, commit: @escaping (String) -> Void, cancel: @escaping () -> Void) {
        _name = State(initialValue: initialName); self.commit = commit; self.cancel = cancel
    }
    private var valid: Bool { !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.utf8.count <= 4096 }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("PDF Bookmark").font(.headline)
            TextField("Bookmark Name", text: $name).accessibilityLabel("Bookmark Name")
                .focused($focused).onSubmit { if valid { commit(name) } }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
                Button("Save") { if valid { commit(name) } }.keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }
        .padding(20).frame(width: 360).defaultFocus($focused, true)
    }
}

/// Canonical reader values currently expose supported PDF bookmarks as a flat
/// sequence. Native rows retain UUID identity across title/revision refreshes.
@MainActor private struct ReaderBookmarkOutline: NSViewRepresentable {
    let state: ReaderDocumentState
    func makeCoordinator() -> Coordinator { Coordinator(state: state) }
    func makeNSView(context: Context) -> NSScrollView {
        let outline = OutlineView()
        let column = NSTableColumn(identifier: .init("bookmark"))
        column.title = "PDF Bookmarks"
        outline.addTableColumn(column); outline.outlineTableColumn = column
        outline.headerView = nil; outline.rowHeight = 26
        outline.allowsEmptySelection = true
        outline.dataSource = context.coordinator; outline.delegate = context.coordinator
        outline.target = context.coordinator; outline.doubleAction = #selector(Coordinator.navigate(_:))
        outline.activateSelection = { [weak coordinator = context.coordinator] outline in
            coordinator?.navigate(row: outline.selectedRow, in: outline)
        }
        outline.setAccessibilityLabel("PDF Bookmarks")
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true; scroll.drawsBackground = false
        scroll.documentView = outline
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let outline = scroll.documentView as? NSOutlineView else { return }
        let coordinator = context.coordinator
        coordinator.state = state
        if coordinator.values != state.bookmarks {
            coordinator.values = state.bookmarks
            coordinator.nodes = state.bookmarks.map { item in
                let node = coordinator.byID[item.id] ?? Node(item)
                node.value = item
                return node
            }
            coordinator.byID = Dictionary(uniqueKeysWithValues: coordinator.nodes.map { ($0.value.id, $0) })
            coordinator.updating = true
            outline.reloadData()
            coordinator.updating = false
        }
        let row = coordinator.nodes.firstIndex { $0.value.id == state.selectedBookmarkID }
        if let row, outline.selectedRow != row {
            coordinator.updating = true; outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false); coordinator.updating = false
        } else if row == nil, outline.selectedRow != -1 {
            coordinator.updating = true; outline.deselectAll(nil); coordinator.updating = false
        }
    }
    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        guard let outline = scroll.documentView as? NSOutlineView else { return }
        outline.delegate = nil; outline.dataSource = nil; outline.target = nil
    }
    final class OutlineView: NSOutlineView {
        var activateSelection: ((NSOutlineView) -> Void)?
        override func keyDown(with event: NSEvent) {
            guard (event.keyCode == 36 || event.keyCode == 76 || event.keyCode == 49),
                  event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else {
                super.keyDown(with: event)
                return
            }
            activateSelection?(self)
        }
    }
    final class Node: NSObject {
        var value: ReaderBookmark
        init(_ value: ReaderBookmark) { self.value = value }
    }
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        var state: ReaderDocumentState
        var values: [ReaderBookmark] = []
        var nodes: [Node] = []
        var byID: [UUID: Node] = [:]
        var updating = false
        init(state: ReaderDocumentState) { self.state = state }
        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { item == nil ? nodes.count : 0 }
        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { false }
        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { nodes[index] }
        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let node = item as? Node else { return nil }
            let text = NSTextField(labelWithString: node.value.title)
            text.lineBreakMode = .byTruncatingTail
            text.setAccessibilityLabel(node.value.title)
            return text
        }
        func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
            guard let node = item as? Node else { return nil }
            let row = NSTableRowView()
            row.setAccessibilityLabel(node.value.title)
            row.setAccessibilityIdentifier(node.value.id.uuidString)
            return row
        }
        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard !updating, let outline = notification.object as? NSOutlineView else { return }
            state.selectedBookmarkID = (outline.item(atRow: outline.selectedRow) as? Node)?.value.id
            state.model.reportFocus(.bookmarks)
        }
        @objc func navigate(_ outline: NSOutlineView) {
            navigate(row: outline.clickedRow, in: outline)
        }
        func navigate(row: Int, in outline: NSOutlineView) {
            guard row >= 0, let node = outline.item(atRow: row) as? Node, !state.commandsBlocked else { return }
            Task { await state.navigateBookmark(node.value.id) }
        }
    }
}
