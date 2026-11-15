import AppKit
import SwiftUI

/// NSSearchField already supplies the qualified AX role. This tiny attachment
/// sends Cmd-F to that field without replacing its native editing behavior.
@MainActor struct ReaderSearchFocusBridge: NSViewRepresentable {
    let request: Int
    func makeNSView(context: Context) -> FocusAttachment { FocusAttachment() }
    func updateNSView(_ view: FocusAttachment, context: Context) {
        guard request != view.lastRequest else { return }
        view.lastRequest = request
        view.needsSearchFocus = request > 0
        guard request > 0 else { return }
        view.focusSearch()
    }
    final class FocusAttachment: NSView {
        var lastRequest = 0
        var needsSearchFocus = false
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); focusSearch() }
        func focusSearch() {
            guard needsSearchFocus, let window, let root = window.contentView else { return }
            func search(in view: NSView) -> NSSearchField? {
                if let field = view as? NSSearchField, field.isEnabled { return field }
                return view.subviews.lazy.compactMap { search(in: $0) }.first
            }
            if let field = search(in: root) {
                window.makeFirstResponder(field)
                field.selectText(nil)
                needsSearchFocus = false
            }
        }
    }
}
