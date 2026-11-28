import SwiftUI

@MainActor struct FormsView: View {
    let reader: ReaderDocumentState
    @State private var flattenDecision: FormsFlattenDecision?
    @State private var signature: FormsSignatureDestination?
    private var model: FormsViewModel { reader.forms }
    private var revision: RevisionID? { reader.model.snapshot.currentRevisionID }
    private var blocked: Bool { model.busy || reader.commandsBlocked || !reader.canRead }
    private var fillRestriction: String? { model.restriction([.fill, .annotate], revision: revision) }
    private var signatureRestriction: String? { model.restriction([.annotate], revision: revision) }
    private var flattenRestriction: String? {
        if model.hasDrafts { return "Apply or discard pending form values before flattening." }
        return model.restriction(model.selection.contains { $0.kind == .widget } ? [.edit, .fill, .annotate] : [.edit, .annotate], revision: revision)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Forms").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Close Forms", systemImage: "xmark") {
                    model.visible = false
                    reader.restoreDocumentFocus()
                }.labelStyle(.iconOnly).disabled(model.busy)
            }
            Text(model.status).accessibilityIdentifier("forms.status").accessibilityValue(model.status)
            if let error = model.error {
                Text(error).foregroundStyle(.red).textSelection(.enabled)
                    .accessibilityIdentifier("forms.unavailableReason").accessibilityValue(error)
            }
            if model.hasDrafts {
                Text(model.draftsMatch(revision) ? "Pending values are not saved. Apply or discard them before flattening or placing a visual signature."
                     : "The PDF changed. Pending values were retained but cannot be applied to this revision. Discard them to edit again.")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("forms.pendingDrafts")
                Button("Discard Pending Values") { model.discardDrafts(); report("Pending form values discarded") }
                    .disabled(model.busy).accessibilityIdentifier("forms.discardDrafts")
            }
            if let snapshot = model.snapshot, snapshot.revision == revision {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let fillRestriction { Text(fillRestriction).foregroundStyle(.secondary) }
                        GroupBox("Existing Fields") {
                            VStack(alignment: .leading, spacing: 10) {
                                if snapshot.inventory.fields.isEmpty { Text("No supported interactive fields on this PDF.") }
                                ForEach(snapshot.inventory.fields, id: \.fieldID) { field in
                                    fieldControl(field).disabled(blocked || fillRestriction != nil || field.flags.readOnly || !model.draftsMatch(revision))
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        GroupBox("Select Items to Flatten") {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(snapshot.inventory.fields.filter { [.text, .check, .radio].contains($0.type) }, id: \.fieldID) { field in
                                    ForEach(field.widgets.indices, id: \.self) { index in
                                        let widget = field.widgets[index]
                                        if let target = try? FlattenTarget(pageID: widget.pageID, field: field.fullyQualifiedName, widgetID: widget.widgetID) {
                                            select(target, title: field.fullyQualifiedName + (field.widgets.count > 1 ? " (widget \(index + 1))" : ""),
                                                bounds: widget.bounds,
                                                identifier: field.widgets.count == 1 ? field.fullyQualifiedName : "\(field.fullyQualifiedName).\(index + 1)")
                                        }
                                    }
                                }
                                ForEach(snapshot.annotations, id: \.target) { choice in
                                    if let identifier = choice.target.annotationID?.uuidString {
                                        select(choice.target, title: "Square \(choice.ordinal + 1)", bounds: choice.bounds, identifier: identifier)
                                    }
                                }
                                if !snapshot.annotationChoicesComplete {
                                    Text("Some annotations are unavailable for flattening.").foregroundStyle(.secondary)
                                }
                                if !model.selection.isEmpty, let flattenRestriction { Text(flattenRestriction).foregroundStyle(.secondary) }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.accessibilityIdentifier("forms.panel.scroll")
                Button("Apply Form Values") { Task { await apply(snapshot) } }
                    .disabled(blocked || fillRestriction != nil || !model.hasDrafts || !model.draftsMatch(revision))
                HStack {
                    Button("Visual Signature…") { openSignature() }.disabled(blocked || signatureRestriction != nil || model.hasDrafts)
                    Button("Flatten Selected…") {
                        flattenDecision = .init(revision: snapshot.revision, selection: model.selection)
                    }.disabled(blocked || flattenRestriction != nil || model.selection.isEmpty)
                }
                if fillRestriction == nil, let signatureRestriction { Text(signatureRestriction).foregroundStyle(.secondary) }
            } else if !model.busy {
                Button("Reload Existing Fields") { Task { await reload() } }.disabled(blocked)
            }
        }
        .padding(12).frame(width: 380)
        .task(id: revision) { if !model.busy { await reload() } }
        .onChange(of: reader.canRead) { _, readable in
            if readable, !model.busy, model.snapshot?.revision != revision { Task { await reload() } }
        }
        .sheet(item: $flattenDecision) { decision in
            FormsFlattenSheet(items: decision.selection.map(selectionLabel), cancel: { flattenDecision = nil }, accept: {
                flattenDecision = nil
                Task { await flatten(decision) }
            })
        }
        .sheet(item: $signature) { destination in
            FormsSignatureView(destination: destination, loadPage: { try await signaturePage(destination) },
                cancel: { signature = nil }, place: { mark, bounds in
                signature = nil
                Task { await place(mark, bounds: bounds, destination: destination) }
            })
        }
    }

    @ViewBuilder private func fieldControl(_ field: FormField) -> some View {
        let title = field.fullyQualifiedName + (field.flags.required ? " (required)" : "") + (field.flags.readOnly ? " (read-only)" : "")
        let identifier = "forms.field.\(field.fullyQualifiedName)"
        switch field.type {
        case .text:
            let text = Binding<String>(get: { if case .text(let value) = model.value(for: field) { value } else { "" } },
                set: { model.set(.text($0), for: field) })
            if field.flags.multiline {
                TextField(title, text: text, axis: .vertical).lineLimit(2...5).accessibilityIdentifier(identifier)
            } else { TextField(title, text: text).accessibilityIdentifier(identifier) }
        case .check:
            Toggle(title, isOn: Binding(get: {
                switch model.value(for: field) {
                case .checkbox(let checked): checked
                case .checkboxState(let state): state != "Off"
                default: false
                }
            }, set: { checked in
                if let on = field.options.first?.id { model.set(.checkboxState(checked ? on : "Off"), for: field) }
                else { model.set(.checkbox(checked), for: field) }
            })).toggleStyle(.checkbox).accessibilityIdentifier(identifier)
        case .radio:
            Picker(title, selection: optionBinding(field)) {
                ForEach(field.options, id: \.id) { option in
                    Text(option.label).tag(Optional(option.id)).accessibilityIdentifier("forms.option.\(field.fullyQualifiedName).\(option.id)")
                }
            }.pickerStyle(.radioGroup).accessibilityIdentifier(identifier)
        case .choice:
            if field.choiceMode == .multiSelectList {
                GroupBox(title) {
                    ForEach(field.options, id: \.id) { option in
                        Toggle(option.label, isOn: Binding(get: { selectedOptions(field).contains(option.id) }, set: { checked in
                            var selected = Set(selectedOptions(field))
                            if checked { selected.insert(option.id) } else { selected.remove(option.id) }
                            model.set(.list(field.options.map(\.id).filter { selected.contains($0) }), for: field)
                        })).toggleStyle(.checkbox).accessibilityIdentifier("forms.option.\(field.fullyQualifiedName).\(option.id)")
                    }
                }.accessibilityIdentifier(identifier)
            } else {
                Picker(title, selection: optionBinding(field)) {
                    if field.choiceMode == .singleSelectList && !field.flags.required || optionBinding(field).wrappedValue == nil {
                        Text("No selection").tag(nil as String?)
                    }
                    ForEach(field.options, id: \.id) { option in Text(option.label).tag(Optional(option.id)) }
                }.pickerStyle(.menu).accessibilityIdentifier(identifier)
            }
        case .signature:
            Text("\(title): signature field (read-only). \(VisualSignatureCoordinator.fieldPlacementUnavailableMessage)")
                .accessibilityIdentifier(identifier)
        }
    }

    private func selectedOptions(_ field: FormField) -> [String] {
        if case .list(let options) = model.value(for: field) { return options }
        return []
    }

    private func optionBinding(_ field: FormField) -> Binding<String?> {
        Binding(get: {
            switch model.value(for: field) {
            case .combo(let id), .radio(let id): id
            case .list(let ids): ids.first
            default: nil
            }
        }, set: { id in
            if field.choiceMode == .singleSelectList { model.set(.list(id.map { [$0] } ?? []), for: field) }
            else if let id { model.set(field.type == .radio ? .radio(id) : .combo(id), for: field) }
        })
    }

    private func select(_ target: FlattenTarget, title: String, bounds: PDFRect, identifier: String) -> some View {
        Toggle(locationLabel(title, page: target.pageID, bounds: bounds), isOn: Binding(get: { model.selection.contains(target) },
            set: { model.select(target, enabled: $0) }))
            .toggleStyle(.checkbox).accessibilityIdentifier("forms.select.\(identifier)")
            .disabled(blocked || (model.selection.count >= FormsViewModel.flattenSelectionLimit && !model.selection.contains(target)))
    }

    private func pageLabel(_ page: PageID) -> String {
        guard let index = reader.model.snapshot.pageIDs.firstIndex(of: page) else { return "Unknown page" }
        return "Page \(index + 1)"
    }

    private func selectionLabel(_ target: FlattenTarget) -> String {
        if let field = model.snapshot?.inventory.fields.first(where: { $0.fullyQualifiedName == target.field }),
           let index = field.widgets.firstIndex(where: { $0.widgetID == target.widgetID }) {
            return locationLabel("\(field.fullyQualifiedName) (widget \(index + 1))", page: target.pageID, bounds: field.widgets[index].bounds)
        }
        if let choice = model.snapshot?.annotations.first(where: { $0.target == target }) {
            return locationLabel("Square \(choice.ordinal + 1)", page: target.pageID, bounds: choice.bounds)
        }
        return pageLabel(target.pageID)
    }

    private func locationLabel(_ title: String, page: PageID, bounds: PDFRect) -> String {
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...1))
        return "\(title), \(pageLabel(page)), x \(bounds.x.formatted(format)), y \(bounds.y.formatted(format)), "
            + "\(bounds.width.formatted(format)) × \(bounds.height.formatted(format)) pt"
    }

    private func reload() async {
        guard !blocked, let revision else { return }
        model.busy = true
        defer { model.busy = false }
        do { try await inventory(revision); report("Existing fields ready") }
        catch { reject(error, fallback: "Existing fields are unavailable. The PDF may contain unsupported forms, XFA, or embedded actions.") }
    }

    private func inventory(_ revision: RevisionID) async throws {
        guard !reader.requiresWorkerRecovery, !reader.model.presentation.requiresRecovery else { throw OperationError(code: .recoveryRequired) }
        guard case .inventory(let snapshot) = try await reader.performForms(.inventory, revision: revision), snapshot.revision == revision else {
            throw OperationError(code: .verificationFailed)
        }
        if Task.isCancelled { throw OperationError(code: .cancelled) }
        model.install(snapshot)
    }

    private func apply(_ snapshot: FormsSnapshot) async {
        guard !blocked, fillRestriction == nil, revision == snapshot.revision,
              model.hasDrafts, model.draftsMatch(snapshot.revision) else { return }
        model.beginApply()
        defer { model.finishApply() }
        var expected = snapshot.revision
        var count = 0
        var fieldName = "the selected field"
        do {
            var changes: [(FormValueChange, [PageID])] = []
            for field in snapshot.inventory.fields {
                guard !field.flags.readOnly, field.type != .signature,
                      let value = model.draft(for: field, revision: snapshot.revision) else { continue }
                fieldName = field.fullyQualifiedName
                if field.flags.required && FormsViewModel.isEmpty(value) {
                    rejectMessage("\(fieldName) is required. No form values were applied.")
                    return
                }
                changes.append((try FormValueChange(field: fieldName, value: value), field.widgets.map(\.pageID)))
            }
            guard changes.count == model.pendingDraftCount else {
                rejectMessage("Some pending drafts no longer match editable fields. Discard them before editing again.")
                return
            }
            for (change, pages) in changes {
                try model.checkApplyCancellation()
                fieldName = change.field
                guard case .committed(let session) = try await reader.performForms(.setValue(change, pages: pages), revision: expected),
                      let next = session.currentRevisionID else { throw OperationError(code: .verificationFailed) }
                expected = next
                count += 1
                model.didCommit(field: fieldName, revision: next)
                await Task.yield()
            }
            try model.checkApplyCancellation()
        } catch {
            let refreshNotice = count > 0 && !FormsViewModel.requiresWorkerRecovery(error) ? await refreshAppliedFields(expected) : nil
            let fallback = "Could not apply \(fieldName). The PDF may restrict the value length, format, or appearance."
            let prefix = count == 0 ? "" : "Applied \(count) field \(count == 1 ? "change" : "changes") before stopping. "
            rejectMessage(prefix + FormsViewModel.failure(error, fallback: fallback) + (refreshNotice.map { " \($0)" } ?? ""))
            return
        }
        let refreshNotice = await refreshAppliedFields(expected)
        report(FormsViewModel.appliedValuesMessage(refreshNotice: refreshNotice))
    }

    private func refreshAppliedFields(_ revision: RevisionID) async -> String? {
        await model.refreshAfterApply { try await self.inventory(revision) }
    }

    private func flatten(_ decision: FormsFlattenDecision) async {
        guard !blocked, let current = revision, flattenRestriction == nil else {
            rejectMessage("The document or selection changed. Review the selection before flattening.")
            return
        }
        model.busy = true
        defer { model.busy = false }
        do {
            let command = try decision.command(revision: current, selection: model.selection)
            guard case .committed(let session) = try await reader.performForms(.flatten(command), revision: current),
                  let next = session.currentRevisionID else { throw OperationError(code: .verificationFailed) }
            await refreshAfterCommit(next, success: "Selection flattened")
        } catch { reject(error, fallback: "Could not flatten the selection. Stored appearances or form structure could not be verified and preserved.") }
    }

    private func openSignature() {
        guard !blocked, !model.hasDrafts, signatureRestriction == nil, let revision,
              let payload = reader.displayPayload, payload.revisionID == revision,
              let page = payload.pages.first(where: { $0.pageID == reader.selectedPageID }) else { return }
        signature = .init(revision: revision, page: page.pageID, pageLabel: pageLabel(page.pageID), geometry: page.geometry)
    }

    private func matches(_ destination: FormsSignatureDestination) -> Bool {
        revision == destination.revision && reader.selectedPageID == destination.page
            && reader.displayPayload?.revisionID == destination.revision
            && reader.displayPayload?.pages.first(where: { $0.pageID == destination.page })?.geometry == destination.geometry
    }

    private func signaturePage(_ destination: FormsSignatureDestination) async throws -> CGImage {
        guard matches(destination) else { throw OperationError(code: .revisionConflict) }
        guard destination.bounds(horizontal: 50, vertical: 50) != nil else { throw OperationError(code: .unsupportedContent) }
        let request = try PagesRaster.request(page: destination.page, geometry: destination.geometry, edge: 432)
        let raster = try await reader.renderPage(request)
        let image = try await PagesRaster.image(raster)
        guard matches(destination) else { throw OperationError(code: .revisionConflict) }
        return image
    }

    private func place(_ mark: ReviewVisualMark, bounds: PDFRect, destination: FormsSignatureDestination) async {
        guard !blocked, !model.hasDrafts, matches(destination), signatureRestriction == nil else {
            rejectMessage("The document changed or no longer permits visual signatures. Review the current page before placing a mark.")
            return
        }
        model.busy = true
        defer { model.busy = false }
        do {
            let next = try await reader.placeFormsSignature(revision: destination.revision, page: destination.page, bounds: bounds, mark: mark)
            await refreshAfterCommit(next, success: VisualSignatureCoordinator.placedMessage)
        } catch { reject(error, fallback: "Could not place this visual signature. The mark or the PDF’s contents may be unsupported.") }
    }

    private func refreshAfterCommit(_ revision: RevisionID, success: String) async {
        do { try await inventory(revision); report(success) }
        catch { rejectMessage("\(success). \(FormsViewModel.refreshFailure(error))") }
    }

    private func report(_ text: String) { model.error = nil; model.status = text; reader.announce(text) }
    private func rejectMessage(_ text: String) { model.error = text; model.status = "Forms action unavailable"; reader.announce(text) }
    private func reject(_ error: any Error, fallback: String) { rejectMessage(FormsViewModel.failure(error, fallback: fallback)) }
}

@MainActor private struct FormsFlattenSheet: View {
    let items: [String]
    let cancel: () -> Void
    let accept: () -> Void
    private let disclosure = "Selected items will no longer be editable. Their stored appearances may differ from the live view."

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Flatten Selected Items?").font(.headline).accessibilityAddTraits(.isHeader)
            Text(disclosure).accessibilityIdentifier("forms.flatten.disclosure").accessibilityValue(disclosure)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(items.indices, id: \.self) { index in Text("\(index + 1). \(items[index])") }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 180)
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Flatten", action: accept)
            }
        }.padding(20).frame(width: 440)
    }
}

#Preview("Flatten consent") {
    FormsFlattenSheet(items: ["Page 1: Applicant name (widget 1)", "Page 2: Square"], cancel: {}, accept: {})
}
