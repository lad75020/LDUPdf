import AppKit
import SwiftUI

/// Only intercept the close decision. All other delegate messages continue to
/// SwiftUI's original delegate, which remains responsible for its WindowGroup.
@MainActor struct ReaderWindowBridge: NSViewRepresentable {
    let state: ReaderWindowState
    func makeCoordinator() -> CloseProxy { CloseProxy(state: state) }
    func makeNSView(context: Context) -> AttachmentView {
        let view = AttachmentView()
        view.proxy = context.coordinator
        return view
    }
    func updateNSView(_ view: AttachmentView, context: Context) { view.scheduleAttachment() }
    static func dismantleNSView(_ view: AttachmentView, coordinator: CloseProxy) { coordinator.detach() }

    final class AttachmentView: NSView {
        weak var proxy: CloseProxy?
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); scheduleAttachment() }
        func scheduleAttachment() {
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.proxy?.attach(self.window)
            }
        }
    }
    final class CloseProxy: NSObject, NSWindowDelegate {
        let state: ReaderWindowState
        weak var window: NSWindow?
        // NSObject's introspection overrides are nonisolated. AppKit may ask
        // which optional methods exist outside a UI mutation; a weak reference
        // can be read there without moving the delegate or invoking its UI work.
        nonisolated(unsafe) private weak var previous: (any NSWindowDelegate)?
        private var closing = false
        init(state: ReaderWindowState) { self.state = state }
        func attach(_ window: NSWindow?) {
            guard let window, self.window !== window else { return }
            detach()
            self.window = window; state.nativeWindow = window
            previous = window.delegate
            window.delegate = self
            state.application.register(state)
            if let request = state.application.takeWindowRequest() {
                switch request {
                case .openPanel: state.openPanel()
                case .recent(let url): state.openRecent(url)
                }
            }
            for name in [NSControl.textDidBeginEditingNotification, NSControl.textDidChangeNotification,
                         NSControl.textDidEndEditingNotification, NSText.didBeginEditingNotification,
                         NSText.didChangeNotification, NSText.didEndEditingNotification,
                         Notification.Name.NSUndoManagerDidUndoChange, Notification.Name.NSUndoManagerDidRedoChange,
                         Notification.Name.NSUndoManagerDidCloseUndoGroup] {
                NotificationCenter.default.addObserver(self, selector: #selector(editingChanged(_:)), name: name, object: nil)
            }
        }
        func detach() {
            if let window, window.delegate === self { window.delegate = previous }
            if state.nativeWindow === window { state.nativeWindow = nil }
            state.application.unregister(state)
            NotificationCenter.default.removeObserver(self)
            window = nil; previous = nil
        }
        @objc private func editingChanged(_ notification: Notification) { state.editHistoryVersion += 1 }
        func windowDidResize(_ notification: Notification) {
            // Opening the inspector grows SwiftUI's minimum content width.
            // Keep the enlarged native window inside its actual display rather
            // than leaving the right-hand editor controls beyond the screen.
            defer { previous?.windowDidResize?(notification) }
            guard let window, (state.active?.editor.visible == true || state.active?.review.visible == true || state.pages.visible),
                  let visible = window.screen?.visibleFrame,
                  window.frame.width <= visible.width,
                  window.frame.height <= visible.height else { return }
            let frame = window.frame
            let origin = NSPoint(x: min(max(frame.minX, visible.minX), visible.maxX - frame.width),
                                 y: min(max(frame.minY, visible.minY), visible.maxY - frame.height))
            if origin != frame.origin { window.setFrameOrigin(origin) }
        }
        nonisolated override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || previous?.responds(to: selector) == true
        }
        nonisolated override func forwardingTarget(for selector: Selector!) -> Any? {
            if previous?.responds(to: selector) == true { return previous }
            return super.forwardingTarget(for: selector)
        }
        func windowShouldClose(_ sender: NSWindow) -> Bool {
            guard !closing, !state.application.isBusy else { return false }
            closing = true
            Task {
                defer { closing = false }
                guard await state.closeWindow() else { return }
                guard previous?.windowShouldClose?(sender) ?? true else { return }
                // close() follows a resolved decision; performClose would ask us again.
                sender.close()
            }
            return false
        }
    }
}
