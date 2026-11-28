import AppKit
import Darwin
import UniformTypeIdentifiers

@MainActor enum ReaderPanels {
    static func open(in window: NSWindow) async -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        return await withCheckedContinuation { continuation in
            panel.beginSheetModal(for: window) { response in
                continuation.resume(returning: response == .OK ? panel.url : nil)
            }
        }
    }

    static func save(in window: NSWindow, title: String,
                     contentTypes: [UTType] = [.pdf], outputName: String? = nil, review: String? = nil,
                     report: @escaping @MainActor (String?) -> Void) async -> FileAccessSelection? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = contentTypes
        panel.canCreateDirectories = true
        panel.title = "Save a New Copy"
        panel.message = (review.map { $0 + "\n\n" } ?? "") + "Choose a new filename. Existing files and the original are never replaced."
        panel.nameFieldStringValue = outputName ?? (title as NSString).deletingPathExtension + " copy.pdf"
        let delegate = ReaderSavePanelDelegate(panel: panel, defaultExtension: contentTypes.first?.preferredFilenameExtension ?? "pdf", report: report)
        panel.delegate = delegate
        let response: NSApplication.ModalResponse = await withCheckedContinuation { continuation in
            panel.beginSheetModal(for: window) { response in continuation.resume(returning: response) }
        }
        // NSSavePanel's delegate is weak. Retain it across the whole sheet.
        delegate.invalidate()
        panel.delegate = nil
        guard response == .OK, let url = panel.url else { return nil }
        return FileAccessSelection(id: UUID(), selectedURL: url, role: .outputWrite)
    }

    static func resource(in window: NSWindow, purpose: EditorResourcePurpose) async -> FileAccessSelection? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false; panel.canChooseDirectories = false
        switch purpose {
        case .font: panel.title = "Choose a TrueType Font"; panel.allowedContentTypes = [UTType(filenameExtension: "ttf") ?? .data]
        case .image: panel.title = "Choose an Image"; panel.allowedContentTypes = [.png, .jpeg]
        case .attachment: panel.title = "Choose an Attachment"; panel.allowedContentTypes = [.data]
        }
        let response = await withCheckedContinuation { continuation in
            panel.beginSheetModal(for: window) { continuation.resume(returning: $0) }
        }
        guard response == .OK, let url = panel.url else { return nil }
        return FileAccessSelection(id: UUID(), selectedURL: url, role: .sourceRead)
    }

    static func closeDecision(in window: NSWindow, title: String, recovery: Bool) async -> NSApplication.ModalResponse {
        let alert = NSAlert()
        alert.messageText = recovery ? "Recover the document worker?" : "Save changes to “\(title)”?"
        alert.informativeText = recovery
            ? "Recovery does not replay the failed action. You can also discard this document's working state or cancel closing."
            : "Save creates a new copy. Discard closes the working copy and leaves the original unchanged."
        alert.addButton(withTitle: recovery ? "Recover Worker" : "Save New Copy")
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        return await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: window) { continuation.resume(returning: $0) }
        }
    }
}

/// Exact, selected destination only. No directory enumeration and no source read.
/// lstat rejects files, directories, hard links and even dangling symlinks. The
/// publisher is still the atomic no-overwrite authority after this UI preflight.
nonisolated enum ReaderDestinationCheck {
    static func refusal(for url: URL) -> String? {
        guard url.isFileURL, !url.path.contains("\u{0000}") else {
            return "Choose a local filename for the new copy."
        }
        var value = stat()
        let result = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return lstat(path, &value)
        }
        if result == 0 { return "A file already uses that name. Choose another name for the new copy." }
        guard errno == ENOENT else { return "The destination could not be checked. Choose another location or check its permissions." }
        return nil
    }
}

@MainActor final class ReaderSavePanelDelegate: NSObject, NSOpenSavePanelDelegate {
    private weak var panel: NSSavePanel?
    private let report: @MainActor (String?) -> Void
    private let errorField = NSTextField(wrappingLabelWithString: "")
    private let defaultExtension: String
    private var approvedURL: URL?
    private var checkedURL: URL?
    private var checkedRefusal: String?
    private var pendingURL: URL?
    private var active = true
    private var checkTask: Task<Void, Never>?
    private var nameObservation: NSKeyValueObservation?
    private var directoryObservation: NSKeyValueObservation?

    init(panel: NSSavePanel, defaultExtension: String = "pdf", report: @escaping @MainActor (String?) -> Void) {
        self.panel = panel; self.report = report; self.defaultExtension = defaultExtension
        super.init()
        errorField.setAccessibilityIdentifier("reader.error")
        errorField.textColor = .systemRed
        errorField.preferredMaxLayoutWidth = 420
        errorField.frame = NSRect(x: 0, y: 0, width: 420, height: 44)
        panel.accessoryView = errorField
        nameObservation = panel.observe(\.nameFieldStringValue, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.checkCurrentDestination() }
        }
        directoryObservation = panel.observe(\.directoryURL, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.checkCurrentDestination() }
        }
    }
    func invalidate() {
        active = false; checkTask?.cancel(); checkTask = nil
        nameObservation?.invalidate(); directoryObservation?.invalidate()
        nameObservation = nil; directoryObservation = nil
    }
    private func candidate(filename: String) -> URL? {
        guard active, let directory = panel?.directoryURL,
              !filename.isEmpty, !filename.contains("/"), !filename.contains("\u{0000}") else { return nil }
        let name = (filename as NSString).pathExtension.isEmpty ? filename + "." + defaultExtension : filename
        return directory.appendingPathComponent(name).standardizedFileURL
    }
    func panelSelectionDidChange(_ sender: Any?) { checkCurrentDestination() }
    func panel(_ sender: Any, didChangeToDirectoryURL url: URL?) { checkCurrentDestination() }
    private func checkCurrentDestination() {
        guard let panel else { return }
        scheduleCheck(filename: panel.nameFieldStringValue)
    }
    private func scheduleCheck(filename: String) {
        guard let candidate = candidate(filename: filename), pendingURL != candidate, checkedURL != candidate else { return }
        approvedURL = nil; checkedURL = nil; checkedRefusal = nil; pendingURL = candidate
        errorField.stringValue = "Checking destination…"
        checkTask?.cancel()
        checkTask = Task { [weak self] in
            let refusal = await Task.detached { ReaderDestinationCheck.refusal(for: candidate) }.value
            guard !Task.isCancelled, let self, self.active, self.pendingURL == candidate,
                  let panel = self.panel, self.candidate(filename: panel.nameFieldStringValue) == candidate else { return }
            self.pendingURL = nil; self.checkedURL = candidate; self.checkedRefusal = refusal
            self.errorField.stringValue = refusal ?? ""
            self.errorField.setAccessibilityValue(refusal ?? "")
            self.report(refusal)
            NSAccessibility.post(element: self.errorField, notification: .valueChanged)
        }
    }
    // Normal native confirmation stays user-driven. NSSavePanel.ok: is not
    // implemented on current remote panels; never synthesize a retry or block
    // the main actor while checking a selected filename.
    func panel(_ sender: Any, userEnteredFilename filename: String, confirmed okFlag: Bool) -> String? {
        guard let candidate = candidate(filename: filename) else { return nil }
        if okFlag, checkedURL == candidate, checkedRefusal == nil {
            approvedURL = candidate
            return filename // AppKit, not the delegate, appends its required extension.
        }
        scheduleCheck(filename: filename)
        return okFlag ? nil : filename
    }
    func panel(_ sender: Any, validate url: URL) throws {
        guard active, approvedURL == url.standardizedFileURL else {
            let message = "The destination changed. Choose another name and save again."
            errorField.stringValue = message; errorField.setAccessibilityValue(message); report(message)
            throw NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileWriteFileExists.rawValue,
                userInfo: [NSLocalizedDescriptionKey: message])
        }
        approvedURL = nil
    }
}
