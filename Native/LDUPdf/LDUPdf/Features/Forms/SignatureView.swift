import SwiftUI

nonisolated struct FormsSignatureDestination: Identifiable, Sendable {
    let id = UUID()
    let revision: RevisionID
    let page: PageID
    let pageLabel: String
    let geometry: PageGeometry

    func bounds(horizontal: Double, vertical: Double) -> PDFRect? {
        guard (0...100).contains(horizontal), (0...100).contains(vertical),
              let geometry = try? geometry.validated() else { return nil }
        let box = ReaderPageTransform.visibleBox(geometry)
        guard !box.isEmpty, !box.isNull else { return nil }
        let horizontalFraction = horizontal / 100, verticalFraction = vertical / 100
        let x: Double, y: Double
        switch geometry.rotationDegrees {
        case 0: (x, y) = (horizontalFraction, 1 - verticalFraction)
        case 90: (x, y) = (verticalFraction, horizontalFraction)
        case 180: (x, y) = (1 - horizontalFraction, verticalFraction)
        case 270: (x, y) = (1 - verticalFraction, 1 - horizontalFraction)
        default: return nil
        }
        let quarterTurn = geometry.rotationDegrees == 90 || geometry.rotationDegrees == 270
        let width = quarterTurn ? min(46, box.width * 0.2) : min(180, box.width * 0.8)
        let height = quarterTurn ? min(180, box.height * 0.8) : min(46, box.height * 0.2)
        let bounds = PDFRect(x: box.minX + (box.width - width) * x, y: box.minY + (box.height - height) * y,
            width: width, height: height)
        guard (try? ReviewAdmission.rect(bounds)) != nil else { return nil }
        return bounds
    }
}

@MainActor struct FormsSignatureView: View {
    private enum Mode: String, CaseIterable { case typed = "Typed", drawn = "Drawn" }

    let destination: FormsSignatureDestination
    let loadPage: () async throws -> CGImage
    let cancel: () -> Void
    let place: (ReviewVisualMark, PDFRect) -> Void
    @State private var mode = Mode.typed
    @State private var signer = ""
    @State private var strokes: [[CGPoint]] = []
    @State private var activeStroke: [CGPoint] = []
    @State private var pageImage: CGImage?
    @State private var previewFailed = false
    @State private var horizontal = 50.0
    @State private var vertical = 50.0
    @State private var positionSelected = false

    private var selectedBounds: PDFRect? {
        guard pageImage != nil, positionSelected else { return nil }
        return destination.bounds(horizontal: horizontal, vertical: vertical)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Visual Signature").font(.headline).accessibilityAddTraits(.isHeader)
            Text(VisualSignatureCoordinator.disclosure)
                .accessibilityIdentifier("forms.signature.disclosure")
                .accessibilityValue(VisualSignatureCoordinator.disclosure)
            Text("No reusable signature is saved.").foregroundStyle(.secondary)
            Picker("Signature method", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { choice in Text(choice.rawValue).tag(choice) }
            }.pickerStyle(.menu).accessibilityIdentifier("forms.signature.mode")
            if mode == .typed {
                TextField("Name", text: $signer).accessibilityIdentifier("forms.signature.signer")
                Text("Type a single line. The PDF may refuse unsupported characters or a mark that does not fit.")
                    .foregroundStyle(.secondary)
            } else {
                drawingSurface
                Button("Clear Drawing") { strokes.removeAll(); activeStroke.removeAll() }.disabled(strokes.isEmpty)
                Text("Draw with a pointer, or choose Typed to use the keyboard.").foregroundStyle(.secondary)
            }
            placementControls
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Place Visual Signature") { if let mark, let selectedBounds { place(mark, selectedBounds) } }
                    .disabled(mark == nil || selectedBounds == nil)
            }
        }.padding(20).frame(width: 440)
            .task(id: destination.id) {
                do {
                    let image = try await loadPage()
                    try Task.checkCancellation()
                    pageImage = image
                } catch {
                    if !Task.isCancelled { previewFailed = true }
                }
            }
    }

    @ViewBuilder private var placementControls: some View {
        if let pageImage {
            Text("Place on \(destination.pageLabel)").accessibilityAddTraits(.isHeader)
            Text("Click the page or use the position controls. Option-Command-1 selects Bottom Left.")
                .foregroundStyle(.secondary)
            pagePreview(pageImage).frame(maxWidth: .infinity)
            Slider(value: Binding(get: { horizontal }, set: { horizontal = $0; positionSelected = true }), in: 0...100, step: 1) {
                Text("Left to right")
            }.accessibilityIdentifier("forms.signature.horizontal").accessibilityValue("\(Int(horizontal)) percent from the left")
            Slider(value: Binding(get: { vertical }, set: { vertical = $0; positionSelected = true }), in: 0...100, step: 1) {
                Text("Top to bottom")
            }.accessibilityIdentifier("forms.signature.vertical").accessibilityValue("\(Int(vertical)) percent from the top")
            HStack {
                Button("Center") { choose(horizontal: 50, vertical: 50) }
                Button("Bottom Left") { choose(horizontal: 0, vertical: 100) }
                    .keyboardShortcut("1", modifiers: [.command, .option])
                    .accessibilityIdentifier("forms.signature.bottomLeft")
            }
        } else if previewFailed {
            Text("Could not load the selected page. Close this sheet and reopen Visual Signature to try again.")
                .foregroundStyle(.secondary)
        } else {
            ProgressView("Rendering \(destination.pageLabel)…")
        }
    }

    private func pagePreview(_ image: CGImage) -> some View {
        let scale = 216 / CGFloat(max(image.width, image.height))
        let frame = CGRect(x: 0, y: 0, width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        return Image(decorative: image, scale: 1).resizable().frame(width: frame.width, height: frame.height)
            .overlay {
                Path { path in
                    if let selectedBounds, let region = PagesRaster.region(selectedBounds, geometry: destination.geometry, target: frame) {
                        path.addRect(region)
                    }
                }.stroke(.blue, style: StrokeStyle(lineWidth: 2, dash: [5, 3])).allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { tap in
                guard let example = destination.bounds(horizontal: 50, vertical: 50),
                      let region = PagesRaster.region(example, geometry: destination.geometry, target: frame),
                      frame.width > region.width, frame.height > region.height else { return }
                func travel(_ point: CGFloat, mark: CGFloat, extent: CGFloat) -> Double {
                    min(100, max(0, (100 * (point - mark / 2) / (extent - mark)).rounded()))
                }
                choose(horizontal: travel(tap.location.x, mark: region.width, extent: frame.width),
                    vertical: travel(tap.location.y, mark: region.height, extent: frame.height))
            })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Placement preview, \(destination.pageLabel)")
            .accessibilityValue(positionSelected ? "Selected: \(Int(horizontal)) percent from left, \(Int(vertical)) percent from top" : "No position selected")
            .accessibilityHint("Use the position sliders or keyboard shortcut to choose a position without a pointer.")
            .accessibilityIdentifier("forms.signature.pagePreview")
    }

    private func choose(horizontal: Double, vertical: Double) {
        self.horizontal = horizontal
        self.vertical = vertical
        positionSelected = true
    }

    private var drawingSurface: some View {
        GeometryReader { geometry in
            Canvas { context, size in
                for stroke in strokes + [activeStroke] where stroke.count >= 2 {
                    var path = Path()
                    path.addLines(stroke.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) })
                    context.stroke(path, with: .color(.primary), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }
            }
            .background(.background, in: RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.secondary) }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1).onChanged { drag in
                guard strokes.count < 32 else { return }
                if activeStroke.isEmpty { addPoint(drag.startLocation, size: geometry.size) }
                addPoint(drag.location, size: geometry.size)
            }.onEnded { drag in
                if !activeStroke.isEmpty { addPoint(drag.location, size: geometry.size) }
                if activeStroke.count >= 2 { strokes.append(activeStroke) }
                activeStroke.removeAll()
            })
        }.frame(height: 112)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Draw signature")
            .accessibilityHint("Choose Typed to use the keyboard.")
            .accessibilityIdentifier("forms.signature.canvas")
    }

    private func addPoint(_ location: CGPoint, size: CGSize) {
        guard size.width > 0, size.height > 0, activeStroke.count < 128 else { return }
        let point = CGPoint(x: min(1, max(0, location.x / size.width)), y: min(1, max(0, location.y / size.height)))
        if activeStroke.last != point { activeStroke.append(point) }
    }

    private var mark: ReviewVisualMark? {
        let candidate: ReviewVisualMark
        switch mode {
        case .typed:
            let name = signer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.contains(where: \.isNewline) else { return nil }
            candidate = .typed(text: name, fontName: "Helvetica")
        case .drawn:
            candidate = .drawn(strokes: strokes.map { stroke in
                stroke.map { PDFPoint(x: Double($0.x) * 380, y: (1 - Double($0.y)) * 112) }
            })
        }
        return (try? VisualSignatureValue(mark: candidate))?.mark
    }
}

#Preview("Visual signature") {
    let box = PDFRect(x: 0, y: 0, width: 320, height: 360)
    FormsSignatureView(destination: .init(revision: .init(rawValue: UUID()), page: .init(rawValue: UUID()), pageLabel: "Page 1",
        geometry: .init(mediaBox: box, cropBox: box, rotationDegrees: 0)), loadPage: {
            guard let context = CGContext(data: nil, width: 320, height: 360, bitsPerComponent: 8, bytesPerRow: 1280,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw OperationError(code: .verificationFailed)
            }
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 320, height: 360))
            guard let image = context.makeImage() else { throw OperationError(code: .verificationFailed) }
            return image
        }, cancel: {}, place: { _, _ in })
}
