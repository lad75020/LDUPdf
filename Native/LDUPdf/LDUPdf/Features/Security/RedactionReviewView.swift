import SwiftUI

@MainActor struct RedactionReviewView: View {
    let manifest: SanitizedRasterManifest
    let cancel: () -> Void
    let accept: () -> Void
    @State private var acknowledged = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SecurityReviewHeading("Review Redactions")
            Text("The entire document (\(manifest.pages.count) \(manifest.pages.count == 1 ? "page" : "pages")) will become an image-only PDF at \(Int(manifest.render.dpi)) DPI.")
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("security.rasterDisclosure")
            Text("The new copy loses searchable and selectable text, editable vectors, forms, links, metadata, layers, attachments, outlines, and interactive content. OCR is not added.")
                .fixedSize(horizontal: false, vertical: true)
            Text("Mask layout from the prepared review, including a \(manifest.render.edgeMarginPixels)-pixel edge margin. This diagram shows mask placement only. The reader shows the source pages.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(manifest.pages.indices, id: \.self) { index in
                        let page = manifest.pages[index]
                        if !page.masks.isEmpty {
                            HStack(spacing: 12) {
                                RedactionMaskDiagram(page: page).frame(width: 100, height: 76)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Page \(index + 1)").fontWeight(.medium)
                                    Text("\(page.masks.count) \(page.masks.count == 1 ? "mask" : "masks")")
                                    ForEach(page.masks, id: \.self) { mask in
                                        Text("x \(mask.x), y \(mask.y) · \(mask.width) × \(mask.height) px")
                                            .font(.caption.monospacedDigit())
                                    }
                                }
                            }.accessibilityElement(children: .contain)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 140)
            SecurityRetentionNotice()
            Toggle("I accept these permanent whole-document losses in the new copy.", isOn: $acknowledged)
                .toggleStyle(.checkbox)
            SecurityReviewButtons(title: "Choose Save Location…", enabled: acknowledged, cancel: cancel, accept: accept)
        }
        .padding(20).frame(width: 500)
    }
}

@MainActor private struct RedactionMaskDiagram: View {
    let page: SanitizedRasterPageManifest

    var body: some View {
        Canvas { context, size in
            let width = CGFloat(page.pixelWidth), height = CGFloat(page.pixelHeight)
            guard width > 0, height > 0 else { return }
            let scale = min((size.width - 2) / width, (size.height - 2) / height)
            let paper = CGRect(x: (size.width - width * scale) / 2, y: (size.height - height * scale) / 2,
                               width: width * scale, height: height * scale)
            context.fill(Path(paper), with: .color(.white))
            context.stroke(Path(paper), with: .color(.secondary), lineWidth: 1)
            for mask in page.masks {
                let rect = CGRect(x: paper.minX + CGFloat(mask.x) * scale, y: paper.minY + CGFloat(mask.y) * scale,
                                  width: CGFloat(mask.width) * scale, height: CGFloat(mask.height) * scale)
                context.fill(Path(rect), with: .color(.black))
            }
        }
    }
}
