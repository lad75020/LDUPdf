import Foundation
import Observation
import SwiftUI

@MainActor @Observable final class OCRViewModel {
    private static let requiredVisionRevision = 3

    let operation = T101PanelOperation()
    var mode: OCRMode = .searchable
    var language = ""
    var range = ""
    private(set) var revisions: [T101OCRLanguages]
    private(set) var loaded = false
    private(set) var loading = false
    private(set) var reviewLines: [String] = []

    init(revisions: [T101OCRLanguages] = []) {
        self.revisions = revisions
    }

    private var requiredCapabilities: T101OCRLanguages? {
        revisions.first { $0.revision == Self.requiredVisionRevision }
    }
    var runtime: [String] { (requiredCapabilities?.runtime ?? []).sorted() }
    var certified: [String] {
        guard let requiredCapabilities else { return [] }
        return (mode == .searchable ? requiredCapabilities.searchable : requiredCapabilities.editable).sorted()
    }
    var eligibleRevision: Int? {
        guard runtime.contains(language), certified.contains(language) else { return nil }
        return Self.requiredVisionRevision
    }
    var eligibilityStatus: String? {
        guard eligibleRevision == nil else { return nil }
        if revisions.isEmpty { return Self.refusalStatus(for: .providerUnavailable) }
        guard requiredCapabilities != nil else { return "Required Vision OCR revision \(Self.requiredVisionRevision) is unavailable." }
        if !runtime.contains(language) { return Self.refusalStatus(for: .languageUnsupported) }
        return Self.refusalStatus(for: .providerUnqualified)
    }

    private static func refusalStatus(for code: OperationErrorCode?) -> String? {
        switch code {
        case .providerUnavailable: return "OCR provider or Vision revision is unavailable."
        case .languageUnsupported: return "The selected OCR language is outside the supported scope or unavailable from Vision."
        case .providerUnqualified: return "The selected OCR language is not certified for this mode."
        default: return nil
        }
    }

    static func languageName(_ key: String) -> String {
        Locale(identifier: "en_US").localizedString(forIdentifier: key.replacingOccurrences(of: "-", with: "_")) ?? key
    }

    func load(_ window: ReaderWindowState) async {
        guard !loaded, !loading, window.canConvert, let snapshot = window.active?.model.snapshot,
              let revision = snapshot.currentRevisionID, let service = window.application.service,
              window.application.beginCommand() else { return }
        loading = true
        defer { loading = false; window.application.admission.end() }
        do {
            revisions = try await OCRCoordinator(reader: service).capabilities(snapshot.sessionID, revision: revision).revisions
            language = runtime.contains("en-US") ? "en-US" : (runtime.first ?? "")
            operation.status = nil
            loaded = true
        } catch {
            window.application.recordFailure(error)
            operation.status = Self.refusalStatus(for: (error as? OperationError)?.code) ?? ReaderWindowState.message(for: error)
        }
    }

    func start(_ window: ReaderWindowState) {
        guard operation.work == nil, let eligibleRevision, window.canConvert, let document = window.active,
              let revision = document.model.snapshot.currentRevisionID, let service = window.application.service else { return }
        let session = document.model.snapshot
        let pages: [Int]
        do { pages = try ExportControls.pages(range, count: session.pageIDs.count, limit: 32) }
        catch { operation.status = "Enter a valid page range of up to 32 pages."; return }
        guard window.application.beginCommand() else { return }
        let selectedMode = mode, selectedLanguage = language
        reviewLines = []
        operation.status = "Running OCR…"
        operation.work = Task {
            defer { window.application.admission.end(); operation.work = nil }
            do {
                switch try await OCRCoordinator(reader: service).apply(session.sessionID, revision: revision,
                    pages: pages, mode: selectedMode, language: selectedLanguage, visionRevision: eligibleRevision,
                    progress: {
                        guard self.operation.work?.isCancelled == false else { return }
                        self.operation.status = $0.message
                    },
                    review: {
                        self.operation.status = "Waiting for OCR review…"
                        return await self.operation.confirm($0)
                    }) {
                case .needsReview(let lines):
                    reviewLines = lines
                    operation.status = "OCR needs review. No revision was committed."
                case .unchanged:
                    operation.status = "OCR made no changes."
                case .committed(_, let cleanupWarning):
                    do {
                        try await Task { @MainActor in
                            try await document.model.refresh()
                            await document.refreshAfterPagesCommit()
                        }.value
                        window.editHistoryVersion += 1
                        operation.status = cleanupWarning == nil ? "OCR complete" : "OCR complete."
                    } catch {
                        window.application.recordFailure(error)
                        operation.status = "OCR committed, but the reader could not refresh."
                    }
                    if cleanupWarning != nil {
                        window.application.recordFailure(OperationError(code: .recoveryRequired))
                        operation.status = (operation.status ?? "") + " Cleanup could not be confirmed; recovery is required before further work."
                    }
                }
            } catch {
                window.application.recordFailure(error)
                let code = (error as? OperationError)?.code
                if code == .cancelled || error is CancellationError {
                    operation.status = "OCR cancelled. No revision was committed."
                } else {
                    operation.status = Self.refusalStatus(for: code) ?? ReaderWindowState.message(for: error)
                }
            }
        }
    }
}

@MainActor struct OCRView: View {
    let window: ReaderWindowState
    @Bindable var model: OCRViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("OCR").font(.headline)
                Spacer()
                Button("Close") { model.operation.visible = false }
                    .disabled(model.loading || model.operation.work != nil)
            }
            Form {
                Picker("OCR Mode", selection: $model.mode) {
                    Text("Searchable").tag(OCRMode.searchable)
                    Text("Editable").tag(OCRMode.editable)
                }.accessibilityLabel("OCR Mode")
                Picker("Recognition Language", selection: $model.language) {
                    if model.runtime.isEmpty { Text("None available").tag("") }
                    ForEach(model.runtime, id: \.self) { Text(OCRViewModel.languageName($0)).tag($0) }
                }.accessibilityLabel("Recognition Language")
                TextField("Page Range", text: $model.range)
                    .accessibilityLabel("Page Range")
            }.disabled(model.loading || model.operation.work != nil)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if model.loaded {
                        Text("Runtime-supported: \(languageList(model.runtime))")
                        Text("Certified for this mode: \(languageList(model.certified))")
                    } else if model.loading {
                        ProgressView("Checking worker language availability…")
                    } else {
                        Button("Check Languages") { Task { await model.load(window) } }.disabled(!window.canConvert)
                    }
                    if let status = model.operation.status ?? (model.loaded ? model.eligibilityStatus : nil) {
                        Text(status).accessibilityIdentifier("ocr.status").accessibilityValue(status)
                    }
                    ForEach(model.reviewLines.indices, id: \.self) { Text(model.reviewLines[$0]).textSelection(.enabled) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if model.operation.work != nil { ProgressView("OCR in progress") }
            HStack {
                Button("Run OCR") { model.start(window) }
                    .disabled(!window.canConvert || model.eligibleRevision == nil || model.operation.work != nil)
                if model.operation.work != nil { Button("Cancel") { model.operation.cancel() } }
            }
        }.padding().frame(width: 380)
            .task { await model.load(window) }
            .modifier(T101DisclosureSheet(operation: model.operation, title: "Review OCR changes", accept: "Accept and Run OCR"))
    }

    private func languageList(_ languages: [String]) -> String {
        languages.isEmpty ? "None" : languages.map(OCRViewModel.languageName).joined(separator: ", ")
    }
}
