import SwiftUI

@MainActor struct SecurityView: View {
    let window: ReaderWindowState
    let reader: ReaderDocumentState
    @Bindable var model: SecurityViewModel

    private var source: SecurityViewModel.Source? { .init(reader) }
    private var blocked: Bool {
        reader.commandsBlocked || !reader.canRead || window.application.isBusy || window.application.requiresRecovery
            || window.selectionFailed || model.sheet != nil || model.pending != nil
    }

    var body: some View {
        let marks = model.marks
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button("Protect PDF…") { open(.protect) }
                    .disabled(!available(.protect))
                Button(model.marking ? "Done Marking" : "Mark Redaction…") {
                    model.synchronize(source)
                    model.toggleMarking()
                }.disabled(!available(.redact))
                Button("Review Redactions…") {
                    guard let source else { return }
                    Task { await model.prepare(in: window, source: source) }
                }.disabled(!available(.redact) || model.marks.isEmpty)
                Button("Sanitize PDF…") { open(.sanitize) }
                    .disabled(!available(.sanitize))
                Button("Selective Flatten…") { window.showForms() }
                    .disabled(blocked || !reader.canRead)
                    .help("Open Forms to select the items to flatten. Save a new copy to keep the original and existing backups unchanged.")
                Spacer(minLength: 0)
            }
            if model.marking {
                Text("Drag a rectangle inside a displayed page. Outlines are reversible marks.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if !marks.isEmpty {
                HStack {
                    Menu("Remove Mark…") {
                        ForEach(marks.indices, id: \.self) { index in
                            let mark = marks[index]
                            let page = reader.model.snapshot.pageIDs.firstIndex(of: mark.pageID).map { $0 + 1 } ?? 0
                            Button("Mark \(index + 1) on page \(page)") { model.remove(mark) }
                        }
                    }
                    Button("Clear Marks") { model.clearMarks() }
                    Text("\(marks.count) marked").foregroundStyle(.secondary)
                        .accessibilityIdentifier("security.markCount")
                }
                .disabled(!available(.redact))
            }
            if let status = model.status {
                HStack {
                    if model.operationID != nil { ProgressView().controlSize(.small) }
                    Text(status).accessibilityIdentifier("security.status")
                    if model.operationID != nil {
                        Button("Cancel Security Operation") { model.cancelOperation(in: window) }
                            .disabled(model.cancelling)
                    }
                }.font(.callout)
            }
            if let error = model.error {
                Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled)
                    .accessibilityIdentifier("security.error")
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.bar)
        .onChange(of: source, initial: true) { _, current in model.synchronize(current) }
        .onDisappear { model.dismissReview() }
        .sheet(item: $model.sheet, onDismiss: saveAfterReview) { ticket in
            switch ticket.action {
            case .protect:
                ProtectionReviewView(cancel: model.dismissReview) { model.accept($0, for: ticket) }
            case .redact:
                if let review = model.manifest {
                    RedactionReviewView(manifest: review, cancel: model.dismissReview) { model.accept(.redact(review), for: ticket) }
                }
            case .sanitize:
                SanitizationReviewView(cancel: model.dismissReview) { model.accept(.sanitize, for: ticket) }
            }
        }
    }

    private func available(_ action: SecurityViewModel.Action) -> Bool {
        !blocked && source?.permits(action) == true
    }

    private func open(_ action: SecurityViewModel.Action) {
        guard available(action) else { return }
        model.synchronize(source)
        model.open(action)
    }

    private func saveAfterReview() {
        guard let (binding, decision) = model.takeDecision() else { return }
        Task { await model.save(decision, in: window, source: binding) }
    }
}

@MainActor struct ProtectionReviewView: View {
    let cancel: () -> Void
    let accept: (SecurityViewModel.Decision) -> Void
    @State private var opening = ""
    @State private var owner = ""
    @State private var printing = false
    @State private var copying = false

    private var validPasswords: Bool {
        (1...32).contains(opening.utf8.count) && (1...32).contains(owner.utf8.count)
            && !opening.utf8.elementsEqual(owner.utf8) && !opening.utf8.contains(0) && !owner.utf8.contains(0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SecurityReviewHeading("Protect PDF")
            SecureField("Opening password", text: $opening)
                .accessibilityIdentifier("security.openingPassword")
            SecureField("Owner password", text: $owner)
                .accessibilityIdentifier("security.ownerPassword")
            Text("Use two distinct passwords of 1–32 UTF-8 bytes.")
                .font(.callout).foregroundStyle(.secondary)
            GroupBox("Allowed for readers with the opening password") {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Printing permission", isOn: $printing).toggleStyle(.checkbox)
                    Toggle("Copying permission", isOn: $copying).toggleStyle(.checkbox)
                    Text("Editing, commenting, filling forms, and signing are restricted.")
                        .foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Text("The bounded protection profile has used legacy encryption. Use it only where legacy protection is acceptable.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            SecurityRetentionNotice()
            SecurityReviewButtons(title: "Choose Save Location…", enabled: validPasswords, cancel: {
                clearPasswords()
                cancel()
            }, accept: submit)
        }
        .padding(20).frame(width: 460)
        .onDisappear(perform: clearPasswords)
    }

    private func submit() {
        guard validPasswords, let userCredential = try? EphemeralPDFCredential(password: opening),
              let ownerCredential = try? EphemeralPDFCredential(password: owner) else { return }
        clearPasswords()
        accept(.protect(.init(canCopy: copying, canEdit: false, canAnnotate: false, canFill: false,
                             canSign: false, canPrint: printing), userCredential, ownerCredential))
    }

    private func clearPasswords() {
        opening = ""
        owner = ""
    }
}

@MainActor struct SanitizationReviewView: View {
    let cancel: () -> Void
    let accept: () -> Void
    @State private var metadata = false
    @State private var acknowledged = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SecurityReviewHeading("Sanitize PDF")
            Toggle("Metadata", isOn: $metadata).toggleStyle(.checkbox)
                .onChange(of: metadata) { _, selected in if !selected { acknowledged = false } }
            Text("Removes the PDF document-information dictionary from the new copy. Available for supported, unedited, unsigned, single-page PDFs up to 4 KiB with a classic cross-reference table.")
                .fixedSize(horizontal: false, vertical: true)
            Text("XMP, annotations, attachments, hidden text, and other data are outside this scope.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            SecurityRetentionNotice()
            Toggle("I understand this removal is irreversible in the new copy.", isOn: $acknowledged)
                .toggleStyle(.checkbox).disabled(!metadata)
            SecurityReviewButtons(title: "Choose Save Location…", enabled: metadata && acknowledged,
                                  cancel: cancel, accept: accept)
        }.padding(20).frame(width: 460)
    }
}

@MainActor struct SecurityReviewHeading: View {
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View { Text(title).font(.headline).accessibilityAddTraits(.isHeader) }
}

@MainActor struct SecurityRetentionNotice: View {
    var body: some View {
        Text("The original and any existing backups remain unchanged and may still contain sensitive information.")
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("security.retentionNotice")
    }
}

@MainActor struct SecurityReviewButtons: View {
    let title: String
    let enabled: Bool
    let cancel: () -> Void
    let accept: () -> Void

    var body: some View {
        HStack {
            Spacer()
            Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
            Button(title, action: accept).buttonStyle(.bordered).disabled(!enabled)
        }
    }
}
