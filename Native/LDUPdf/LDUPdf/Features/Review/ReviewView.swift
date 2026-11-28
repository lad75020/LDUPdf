import CoreGraphics
import Foundation
import SwiftUI

/// Native controls over the existing worker-rendered reader. No PDFKit document,
/// file writer or independent undo stack lives in the review inspector.
@MainActor struct ReviewView: View {
    @Bindable var reader: ReaderDocumentState
    @Bindable var review: ReviewViewModel
    var selectAttachment: @MainActor () async -> Void
    var selectExport: @MainActor (ReviewExportFormat) async -> FileAccessSelection?
    @State private var showsComments = false

    init(reader: ReaderDocumentState,
         selectAttachment: @escaping @MainActor () async -> Void = {},
         selectExport: @escaping @MainActor (ReviewExportFormat) async -> FileAccessSelection? = { _ in nil }) {
        self.reader = reader; review = reader.review
        self.selectAttachment = selectAttachment; self.selectExport = selectExport
    }
    private var disabled: Bool { review.busy || reader.commandsBlocked || !reader.canRead }
    private var canAnnotate: Bool { (try? reader.model.snapshot.permissionSnapshot.authorize(.annotate)) != nil }
    private var canCopy: Bool { (try? reader.model.snapshot.permissionSnapshot.authorize(.copy)) != nil }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Review").font(.headline)
                Spacer()
                Button("Close Review", systemImage: "xmark") { review.hide(); reader.restoreDocumentFocus() }
                    .labelStyle(.iconOnly).help("Close Review").disabled(disabled)
            }.padding(12)
            HStack {
                Button("Tools", systemImage: "pencil.tip") { showsComments = false }
                    .accessibilityValue(showsComments ? "Unselected" : "Selected")
                Button("Comments", systemImage: "text.bubble") { showsComments = true }
                    .accessibilityValue(showsComments ? "Selected" : "Unselected")
                Spacer()
                Text("Page " + reader.pageString).foregroundStyle(.secondary)
            }.padding(.horizontal, 12).padding(.bottom, 8).disabled(disabled)
            Divider()
            if showsComments { comments } else { inspector }
            Divider()
            footer
        }
        .frame(minWidth: 330, idealWidth: 360, maxWidth: 380)
        .background(.background)
        .task(id: reader.canRead ? reader.model.snapshot.currentRevisionID : nil) {
            if reader.canRead, !review.busy { await review.refresh(reader: reader) }
        }
    }
    private var inspector: some View {
        Form {
            Section {
                Picker("Review Tool", selection: $review.draft.tool) {
                    ForEach(ReviewTool.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.accessibilityLabel("Review Tool")
                Text("PDF points, lower-left origin before rotation. Unsupported text, geometry and imported content are refused by the service.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if review.draft.tool != .eraser { frameSection }
            if review.draft.tool.usesComment || [.highlight, .underline, .squiggle, .strikeout, .ink].contains(review.draft.tool) {
                Section("Text and author") {
                    TextField("Author", text: $review.draft.author).accessibilityLabel("Author")
                    if review.draft.tool.usesComment {
                        TextField("Comment", text: $review.draft.comment, axis: .vertical).lineLimit(2...5).accessibilityLabel("Comment")
                        Text("Free text uses Helvetica 12. Notes and text boxes use the service's supported appearance.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if review.draft.tool.usesColor { colorSection }
            if review.draft.tool == .measurement { measurementSection }
            if review.draft.tool == .visualSignature { signatureSection }
            if review.draft.tool.usesPoints || (review.draft.tool == .visualSignature && review.draft.drawnSignature) { pointsSection }
            if review.draft.tool == .eraser {
                Section("Ink only") {
                    number("Eraser Radius", $review.draft.eraserRadius)
                    Text("Select an existing Ink annotation or enter its UUID on the current page. Erasing never removes page text, images or vector content. Unsupported Ink styling is refused.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if review.draft.tool == .sticker || review.draft.tool == .stamp {
                Section("Bundled Asset") {
                    Text(review.draft.tool == .sticker ? "Smile Sticker" : "Check Mark Stamp")
                    Text("Twemoji © Twitter, Inc and other contributors, CC BY 4.0. Decorative artwork; no certification or approval claim.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if review.draft.tool == .attachment {
                Section("Selected attachment") {
                    Button("Choose Attachment…") { Task { await selectAttachment() } }
                    if let resource = review.resource { Text(resource.displayName).textSelection(.enabled) }
                    Text("Choose one bounded file through Open. The selection is discarded when the page or revision changes.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            selectionSection
            Section {
                Button(review.draft.tool == .eraser ? "Erase Selected Ink" : "Apply Annotation") {
                    Task { await review.submit(reader: reader) }
                }
                .buttonStyle(.borderedProminent).accessibilityIdentifier("review.apply")
                .keyboardShortcut(.return, modifiers: [.command])
                .help("Apply the current annotation (Command-Return)")
                .disabled(!canAnnotate || (review.draft.tool == .eraser && !review.canMutate(reader: reader)))
                Text("Save creates a new copy. The selected original and existing destinations are never replaced.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped).disabled(disabled)
    }
    private var frameSection: some View {
        Section("Placement") {
            HStack { number("X", $review.draft.x); number("Y", $review.draft.y) }
            HStack { number("Width", $review.draft.width); number("Height", $review.draft.height) }
            if review.draft.tool.usesPoints {
                Text("Points define path and measurement geometry. The placement frame sets the drawing pad's coordinate range.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private var colorSection: some View {
        Section("Style") {
            HStack { number("Red", $review.draft.red); number("Green", $review.draft.green); number("Blue", $review.draft.blue) }
            number("Opacity", $review.draft.opacity)
            if [.ink, .line, .arrow, .rectangle, .ellipse, .polygon, .polyline].contains(review.draft.tool) {
                number("Stroke Width", $review.draft.strokeWidth)
            }
            Text("sRGB components 0–1; opacity greater than 0 through 1.").font(.caption).foregroundStyle(.secondary)
        }
    }
    private var measurementSection: some View {
        Section("Measurement calibration") {
            Picker("Measurement Kind", selection: $review.draft.measurementKind) {
                Text("Length").tag(ReviewMeasurementKind.length)
                Text("Area").tag(ReviewMeasurementKind.area)
                Text("Perimeter").tag(ReviewMeasurementKind.perimeter)
            }.accessibilityLabel("Measurement Kind")
            Picker("Unit", selection: $review.draft.unit) {
                ForEach(ReviewUnit.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.accessibilityLabel("Unit")
            number("Points Per Unit", $review.draft.pointsPerUnit)
            Button("Calibrate") { review.calibrate() }
            Text("Length needs two points; area and perimeter need a simple polygon without a repeated closing point. Recalibrate after changing scale or unit. Measurements describe PDF geometry, not certified dimensions.")
                .font(.caption).foregroundStyle(.secondary)
            if !review.measurementLabel.isEmpty {
                Text(review.measurementLabel).accessibilityIdentifier("review.measurement").accessibilityValue(review.measurementLabel)
            }
        }
    }
    private var signatureSection: some View {
        Section("Visual signature") {
            Text("Visual signature — not a certified digital signature")
                .accessibilityIdentifier("review.signatureDisclosure")
                .accessibilityValue("Visual signature — not a certified digital signature")
            Picker("Signature Mode", selection: $review.draft.drawnSignature) {
                Text("Typed").tag(false); Text("Drawn").tag(true)
            }.accessibilityLabel("Signature Mode")
            if !review.draft.drawnSignature {
                TextField("Signer", text: $review.draft.signer).accessibilityLabel("Signer")
                Text("Single-line Helvetica. Unsupported glyphs or text that does not fit are refused.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("The service scales the entered mark proportionally into the placement frame. Unsupported or inexact placement is refused.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private var pointsSection: some View {
        Section("Drawing and coordinates") {
            TextField("Points", text: $review.draft.points, axis: .vertical).lineLimit(2...6)
                .accessibilityLabel("Points")
                .help("x,y pairs separated by semicolons. One stroke per line for Ink and drawn signatures; other tools use one line.")
            Text("Enter x,y; x,y pairs. Ink and drawn signatures allow one stroke per line. These fields provide a keyboard alternative to drawing and page clicks.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Clear Points") { review.draft.points = "" }
                if review.draft.tool != .line && review.draft.tool != .arrow && review.draft.tool != .callout
                    && !(review.draft.tool == .measurement && review.draft.measurementKind == .length) {
                    Button("Use Frame Corners") { review.useFramePoints() }
                }
            }
            Toggle("Capture Points on Page", isOn: $review.capturePagePoints)
                .help("Each click on the reader adds an unrotated PDF point. Clear the existing points to start a new path.")
            if review.draft.tool == .ink || (review.draft.tool == .visualSignature && review.draft.drawnSignature) {
                ReviewDrawingPad(bounds: .init(x: review.draft.x, y: review.draft.y,
                    width: review.draft.width, height: review.draft.height), points: review.draft.points,
                    append: { review.appendStroke($0) },
                    limitReached: { review.record(OperationError(code: .resourceLimit)) })
                    .frame(height: 130)
                    .id(reader.selectedPageID)
                    .id(reader.model.snapshot.currentRevisionID)
            }
        }
    }
    private var selectionSection: some View {
        Section("Selected annotation") {
            TextField("Annotation UUID", text: $review.annotationUUID).accessibilityLabel("Annotation UUID")
            Button("Select Annotation UUID") { review.selectUUID(reader: reader) }
                .disabled(UUID(uuidString: review.annotationUUID) == nil)
            Text("Comments are listed in the sidebar. Other imported annotations need their stored UUID; they are not inferred from page content.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(review.creations(reader: reader).filter { $0.page == reader.selectedPageID }, id: \.id) { value in
                Button { review.select(value, reader: reader) } label: {
                    VStack(alignment: .leading) {
                        Text(value.tool.rawValue + " · created this session")
                        Text(value.id.uuidString.lowercased()).font(.caption).lineLimit(1).truncationMode(.middle)
                    }
                }.accessibilityIdentifier("review.annotation." + value.id.uuidString.lowercased())
                    .accessibilityValue(review.selectedID == value.id ? "Selected" : "Unselected")
            }
            mutationButtons
        }
    }
    private var comments: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                TextField("Find Comments", text: $review.query).accessibilityLabel("Find Comments")
                TextField("Filter Author", text: $review.authorFilter).accessibilityLabel("Filter Author")
                Picker("Comment Visibility", selection: $review.includeHidden) {
                    Text("Visible only").tag(false); Text("All (including hidden)").tag(true)
                }.accessibilityLabel("Comment Visibility")
                Text("Order: page, Y ascending, X ascending, UUID.").font(.caption).foregroundStyle(.secondary)
                if let message = review.currentCommentsUnavailableMessage(reader: reader) {
                    Text(message).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                        .accessibilityIdentifier("review.commentsUnavailable")
                }
                HStack {
                    Text(review.hasCurrentComments(reader: reader)
                        ? "\(review.currentComments(reader: reader).count) comments" : "Comments not loaded")
                        .accessibilityIdentifier("review.commentCount")
                        .accessibilityValue(review.hasCurrentComments(reader: reader)
                            ? String(review.currentComments(reader: reader).count) : "Unavailable")
                    Spacer()
                    Button("Refresh Comments") { Task { await review.refresh(reader: reader) } }.disabled(!canCopy)
                }
            }.padding([.horizontal, .top], 12)
            List {
                ForEach(review.currentComments(reader: reader), id: \.comment.commentID) { row in
                    Button { review.select(row, reader: reader) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Page \(row.pageNumber) · " + (row.comment.author ?? "No author") + (row.visibility == .hidden ? " · Hidden" : ""))
                                .font(.caption).foregroundStyle(.secondary)
                            Text(row.comment.text).lineLimit(3)
                            if let parent = row.comment.parentCommentID {
                                Text("Reply to " + parent.uuidString.lowercased()).font(.caption).lineLimit(1)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("review.annotation." + row.comment.annotationID.uuidString.lowercased())
                    .accessibilityValue(review.selectedID == row.comment.annotationID ? "Selected" : "Unselected")
                }
                if review.currentComments(reader: reader).isEmpty,
                   review.currentCommentsUnavailableMessage(reader: reader) == nil {
                    Text(review.hasCurrentComments(reader: reader) ? "No comments match this filter." : "Comments have not loaded. Use Refresh Comments.")
                        .foregroundStyle(.secondary)
                }
            }.listStyle(.sidebar)
            VStack(alignment: .leading, spacing: 8) {
                if let id = review.selectedID {
                    Text("Selected: " + id.uuidString.lowercased()).font(.caption).textSelection(.enabled)
                }
                if review.currentComments(reader: reader).count == 1, let row = review.currentComments(reader: reader).first {
                    Button("Select Comment") { review.select(row, reader: reader) }
                }
                mutationButtons
                Divider()
                Toggle("Include Hidden in Exports", isOn: $review.exportHidden)
                Text("Exports contain all comments in the current revision, in the fixed order above, with hidden inclusion as selected. Find and author filters affect this sidebar only.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Export Comment List…") { Task { await review.export(.list, reader: reader, selectDestination: selectExport) } }
                    .disabled(!canCopy)
                Text("JSON Lines (UTF-8, .jsonl)").font(.caption).foregroundStyle(.secondary)
                Button("Export PDF Notes…") { Task { await review.export(.pdfNotes, reader: reader, selectDestination: selectExport) } }
                    .disabled(!canCopy)
            }.padding([.horizontal, .bottom], 12)
        }.disabled(disabled)
    }
    private var mutationButtons: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button("Hide Selected Comment") { Task { await review.setVisibility(false, reader: reader) } }
            Button("Show Selected Comment") { Task { await review.setVisibility(true, reader: reader) } }
            Button("Delete Selected Annotation", role: .destructive) { Task { await review.delete(reader: reader) } }
                .disabled(!review.canDelete(reader: reader))
            Text("Only the selected UUID is changed. Replies are preserved; deleting a parent without its replies is refused.")
                .font(.caption).foregroundStyle(.secondary)
        }.disabled(!review.canMutate(reader: reader) || !canAnnotate)
    }
    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = review.errorMessage {
                Text(error).foregroundStyle(.red).textSelection(.enabled)
                    .accessibilityIdentifier("review.error").accessibilityValue(error)
            }
            Text(review.status).font(.callout).foregroundStyle(.secondary)
                .accessibilityIdentifier("review.status").accessibilityValue(review.status)
            HStack {
                Button("Undo") { Task { await reader.moveHistory(redo: false) } }.disabled(!reader.canUndo || review.busy)
                Button("Redo") { Task { await reader.moveHistory(redo: true) } }.disabled(!reader.canRedo || review.busy)
                Spacer()
                if review.busy || reader.model.presentation.isBusy {
                    ProgressView().controlSize(.small)
                    Button("Cancel Review") { Task { await reader.model.cancelCurrentOperation() } }
                        .disabled(reader.model.presentation.operationID == nil || reader.model.presentation.cancellationRequested)
                }
            }
        }.padding(12)
    }
    private func number(_ title: String, _ value: Binding<Double>) -> some View {
        TextField(title, value: value, format: .number).accessibilityLabel(title)
    }
}

/// A value-only drawing pad. It never paints over or edits the reader's PDF.
/// The adjacent Points field is the complete keyboard-accessible equivalent.
@MainActor private struct ReviewDrawingPad: View {
    let bounds: PDFRect
    let points: String
    let append: ([PDFPoint]) -> Void
    let limitReached: () -> Void
    @State private var stroke: [PDFPoint] = []
    @State private var overflowed = false
    private var valid: Bool { (try? ReviewAdmission.rect(bounds)) != nil }
    var body: some View {
        GeometryReader { geometry in
            Canvas { context, size in
                guard valid else { return }
                let saved = (try? ReviewViewModel.strokes(points)) ?? []
                for line in saved + (stroke.isEmpty ? [] : [stroke]) {
                    var path = Path()
                    for (index, point) in line.enumerated() {
                        let p = CGPoint(x: CGFloat((point.x - bounds.x) / bounds.width) * size.width,
                            y: CGFloat(1 - (point.y - bounds.y) / bounds.height) * size.height)
                        if index == 0 { path.move(to: p) } else { path.addLine(to: p) }
                    }
                    context.stroke(path, with: .color(.primary), lineWidth: 1)
                }
            }
            .background(.quaternary).clipShape(.rect(cornerRadius: 6))
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard valid, geometry.size.width > 0, geometry.size.height > 0 else { return }
                    guard stroke.count < 4096 else { overflowed = true; return }
                    let point = PDFPoint(x: bounds.x + Double(min(max(value.location.x / geometry.size.width, 0), 1)) * bounds.width,
                        y: bounds.y + Double(1 - min(max(value.location.y / geometry.size.height, 0), 1)) * bounds.height)
                    if stroke.last != point { stroke.append(point) }
                }
                .onEnded { _ in
                    if overflowed { limitReached() }
                    else if stroke.count >= 2 { append(stroke) }
                    stroke = []; overflowed = false
                })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Drawing pad")
            .accessibilityHint("Use the Points field above to enter or edit the same strokes with the keyboard.")
        }
    }
}
