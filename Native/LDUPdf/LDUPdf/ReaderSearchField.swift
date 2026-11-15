import AppKit
import SwiftUI

/// NSSearchField preserves the native search-field AX role required by T024.
@MainActor struct ReaderSearchField: NSViewRepresentable {
    @Binding var text: String
    var submit: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = "Search"
        field.setAccessibilityLabel("Search")
        field.target = context.coordinator
        field.action = #selector(Coordinator.search(_:))
        field.delegate = context.coordinator
        field.sendsWholeSearchString = true
        field.sendsSearchStringImmediately = false
        return field
    }
    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
        field.isEnabled = isEnabled
    }
    static func dismantleNSView(_ field: NSSearchField, coordinator: Coordinator) {
        field.delegate = nil; field.target = nil; field.action = nil
    }
    @MainActor final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: ReaderSearchField
        init(_ parent: ReaderSearchField) { self.parent = parent }
        @objc func search(_ field: NSSearchField) {
            parent.text = field.stringValue
            if !field.stringValue.isEmpty { parent.submit() }
        }
        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            parent.text = field.stringValue
        }
    }
}
