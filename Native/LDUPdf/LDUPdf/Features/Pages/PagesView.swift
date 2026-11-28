import CoreGraphics
import SwiftUI

@MainActor struct PagesView: View {
    let window: ReaderWindowState
    @Bindable var model: PagesViewModel
    let reader: ReaderDocumentState
    @State private var splitStart = 0
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Organize Pages").font(.headline)
                Spacer()
                Button("Close Organizer") { model.dismiss(); reader.restoreDocumentFocus() }.disabled(model.busy)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Picker("Page Operation", selection: $model.operation) {
                        ForEach(PagesOperation.allCases) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.menu).accessibilityLabel("Page Operation")
                    operationFields
                    Text("Ranges are one-based, for example 3,1-2,3. Copy occurrences keep that exact order. Insert Before Page accepts page count + 1 to append.")
                        .font(.caption).foregroundStyle(.secondary)
                    PagesThumbnails(reader: thumbnailReader, model: model, window: window)
                }
                .disabled(model.busy)
            }
            if let plan = model.plan {
                ScrollView { review(plan) }.frame(maxHeight: 140)
                if case .move = plan.command {
                    HStack {
                        Button("Source Save As…") { model.chooseMoveOutput(window: window, destination: false) }
                        Button("Destination Save As…") { model.chooseMoveOutput(window: window, destination: true) }
                    }.disabled(model.busy || window.application.isBusy || window.application.requiresRecovery)
                }
                if case .split(let groups) = plan.command {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())]) {
                        ForEach(Array(groups.indices.dropFirst(splitStart).prefix(4)), id: \.self) { index in
                            Button("Save Split Part \(index + 1)…") { model.export(window: window, part: index) }
                        }
                    }.disabled(model.busy || window.application.isBusy || window.application.requiresRecovery)
                    if groups.count > 4 {
                        HStack {
                            Button("Previous Output Parts") { splitStart = max(0, splitStart - 4) }.disabled(splitStart == 0)
                            Button("Next Output Parts") { splitStart += 4 }.disabled(splitStart + 4 >= groups.count)
                        }.disabled(model.busy)
                    }
                }
            }
            HStack {
                Button("Preview Page Operation") { model.preview(window: window) }
                    .disabled(model.busy || window.application.isBusy || window.application.requiresRecovery)
                if model.operation == .extract {
                    Button("Extract Pages…") { model.export(window: window) }
                        .disabled(model.busy || window.application.isBusy || window.application.requiresRecovery)
                } else if model.operation != .split {
                    Button("Apply Page Operation") { model.apply(window: window) }
                        .disabled(model.plan == nil || model.busy || window.application.isBusy || window.application.requiresRecovery)
                }
            }
            if let error = model.error {
                Text(error).foregroundStyle(.red).textSelection(.enabled).lineLimit(3).help(error)
                    .accessibilityIdentifier("pages.error").accessibilityValue(error)
            }
            Text(model.status).textSelection(.enabled).lineLimit(2)
                .accessibilityIdentifier("pages.status").accessibilityValue(model.status)
            if !model.outcomes.isEmpty {
                DisclosureGroup("Completed results (\(model.outcomes.count))") {
                    ScrollView { Text(model.outcomes.joined(separator: "\n")).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(maxHeight: 120)
                }
            }
            HStack {
                if model.busy { ProgressView().controlSize(.small) }
                Button(model.cancellationRequested ? "Cancelling…" : "Cancel Page Operation") { model.cancel() }
                    .disabled(model.cancellationRequested).keyboardShortcut(.cancelAction)
            }
        }
        .padding(12).frame(width: 420)
        .onChange(of: currentBindings) { model.revisionsChanged() }
        .onChange(of: model.splitGroups) { splitStart = 0 }
        .onDisappear { if model.busy { model.cancel() } }
    }
    private var currentBindings: [OperationSourceBinding] {
        window.pagesDocuments.compactMap { document in
            document.model.snapshot.currentRevisionID.map { OperationSourceBinding(sessionID: document.model.snapshot.sessionID, revisionID: $0) }
        }
    }
    private var thumbnailReader: ReaderDocumentState {
        if model.operation == .insert, let source = window.pagesDocuments.first(where: { $0.model.snapshot.sessionID == model.otherID }) { return source }
        return reader
    }
    @ViewBuilder private var operationFields: some View {
        switch model.operation {
        case .reorder: field("Page Order", $model.order)
        case .merge:
            Button("Add PDF…") { model.chooseInput(window: window) }
            field("Input File Order", $model.fileOrder)
            ForEach(window.pagesDocuments.filter { model.inputIDs.contains($0.model.snapshot.sessionID) }, id: \.model.snapshot.sessionID) { input in
                field("Pages from " + input.title, Binding(get: { model.sourceRanges[input.model.snapshot.sessionID] ?? "1-\(input.model.snapshot.pageIDs.count)" },
                    set: { model.sourceRanges[input.model.snapshot.sessionID] = $0 }))
            }
        case .split: field("Split Groups", $model.splitGroups)
            Text("Separate output groups with semicolons. Each part has its own Save As selection.").font(.caption)
        default: field("Page Range", $model.range)
        }
        if model.operation == .insert {
            Picker("Copy From", selection: $model.otherID) {
                Text(reader.title + " (current)").tag(Optional<SessionID>.none)
                ForEach(window.pagesDocuments.filter { $0 !== reader }, id: \.model.snapshot.sessionID) {
                    Text($0.title).tag(Optional($0.model.snapshot.sessionID))
                }
            }
            Button("Choose Insertion PDF…") { model.chooseInput(window: window) }
        }
        if model.operation == .replace {
            Button("Choose Replacement PDF…") { model.chooseInput(window: window) }
            chosenInput
            field("Replacement Pages", $model.replacementPages)
        }
        if model.operation == .move {
            Button("Choose Destination PDF…") { model.chooseInput(window: window) }
            chosenInput
        }
        if model.operation == .insert || model.operation == .move { field("Insert Before Page", $model.insertion) }
        if model.operation == .rotate { field("Degrees", $model.degrees) }
        if model.operation == .crop {
            HStack { field("X", $model.x); field("Y", $model.y) }
            HStack { field("Width", $model.width); field("Height", $model.height) }
        }
        if model.operation == .resize { HStack { field("Page Width", $model.width); field("Page Height", $model.height) } }
    }
    private var chosenInput: some View {
        Text("Selected PDF: " + (window.pagesDocuments.first { $0.model.snapshot.sessionID == model.otherID }?.title ?? "None"))
    }
    private func field(_ title: String, _ value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption)
            TextField(title, text: value).textFieldStyle(.roundedBorder).accessibilityLabel(title)
        }
    }
    @ViewBuilder private func review(_ plan: PagesPlan) -> some View {
        GroupBox("Output and preservation review") {
            VStack(alignment: .leading, spacing: 8) {
                Text(plan.literalOrder).textSelection(.enabled)
                    .accessibilityIdentifier("pages.orderPreview").accessibilityValue(plan.literalOrder)
                Text("References use the uppercase input filename stem and its page number when first selected; copied pages keep their source reference.").font(.caption)
                Text(plan.review).textSelection(.enabled)
                if case .move = plan.command {
                    let preview = zip(plan.sources, plan.orders).map { source, pages in
                        source.titleForUI + ": " + pages.map { plan.references[$0] ?? "?" }.joined(separator: ",")
                    }.joined(separator: "; ")
                    Text(preview).textSelection(.enabled).accessibilityIdentifier("pages.movePreview").accessibilityValue(preview)
                    Text(model.sourceOutput?.selectedURL?.lastPathComponent ?? "Source: private working revision only")
                    Text(model.destinationOutput?.selectedURL?.lastPathComponent ?? "Destination: private working revision only")
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

@MainActor private struct PagesThumbnails: View {
    let reader: ReaderDocumentState
    @Bindable var model: PagesViewModel
    let window: ReaderWindowState
    @State private var images: [PageID: CGImage] = [:]
    @State private var error: String?
    @State private var selected: PageID?
    private var pages: [ReaderPresentationPage] { Array((reader.displayPayload?.pages ?? []).dropFirst(model.thumbnailStart).prefix(8)) }
    private var rangeMembership: Set<Int> {
        Set((try? PagesRangeInput.ordinals(model.range, count: reader.model.snapshot.pageIDs.count)) ?? [])
    }
    private var key: String { (reader.model.snapshot.currentRevisionID?.rawValue.uuidString ?? "") + ":" + String(model.thumbnailStart) }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Thumbnails: " + reader.title).font(.subheadline)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())]) {
                ForEach(pages, id: \.pageID) { page in
                    Button {
                        selected = page.pageID
                        if model.operation != .reorder { model.selectThumbnail(page.ordinal, count: reader.model.snapshot.pageIDs.count) }
                    } label: {
                        VStack {
                            if let image = images[page.pageID] { PagesRasterView(image: image, geometry: page.geometry).frame(height: 72) }
                            else { Image(systemName: "doc").frame(height: 72).accessibilityHidden(true) }
                            Text("\(page.ordinal + 1)").font(.caption)
                        }.frame(maxWidth: .infinity)
                    }
                    .accessibilityLabel("Select page \(page.ordinal + 1), \(model.reference(page.pageID, ordinal: page.ordinal))")
                    .accessibilityValue((model.operation == .reorder ? selected == page.pageID : rangeMembership.contains(page.ordinal)) ? "Selected" : "Not selected")
                    .accessibilityHint(model.operation == .reorder ? "Use Move Earlier, Move Later, or Page Order to reorder." : "Adds or removes this page in Page Range.")
                }
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Button("Previous Thumbnails") { model.thumbnailStart = max(0, model.thumbnailStart - 8) }.disabled(model.thumbnailStart == 0)
                Button("Next Thumbnails") { model.thumbnailStart += 8 }.disabled(model.thumbnailStart + 8 >= reader.model.snapshot.pageIDs.count)
            }.font(.caption)
            if model.operation == .reorder {
                HStack {
                    Button("Move Earlier") { move(-1) }.disabled(selected == nil)
                    Button("Move Later") { move(1) }.disabled(selected == nil)
                }
            }
        }
        .task(id: key) {
            images = [:]; error = nil; selected = nil
            guard let payload = reader.displayPayload, let service = window.application.service else { return }
            let requested = pages
            do {
                for page in requested {
                    try Task.checkCancellation()
                    let request = try PagesRaster.request(page: page.pageID, geometry: page.geometry, edge: 160)
                    let value = try await service.renderPage(session: payload.sessionID, revision: payload.revisionID, viewport: request)
                    try value.validate(snapshot: payload, viewport: request)
                    let image = try await PagesRaster.image(value)
                    try Task.checkCancellation(); images[page.pageID] = image
                }
            } catch {
                if !Task.isCancelled { self.error = "Thumbnail unavailable. " + ReaderWindowState.message(for: error); window.application.recordFailure(error) }
            }
        }
    }
    private func move(_ step: Int) {
        guard let selected, let ordinal = reader.model.snapshot.pageIDs.firstIndex(of: selected),
              var order = try? PagesRangeInput.permutation(model.order, count: reader.model.snapshot.pageIDs.count),
              let from = order.firstIndex(of: ordinal), order.indices.contains(from + step) else { return }
        order.swapAt(from, from + step); model.order = order.map { String($0 + 1) }.joined(separator: ",")
    }
}
