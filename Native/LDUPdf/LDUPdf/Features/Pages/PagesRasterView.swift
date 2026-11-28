import CoreGraphics
import SwiftUI

/// Raw pixels from the shared reader worker, with no PDFKit/AppKit PDF owner.
nonisolated enum PagesRaster {
    static func request(page: PageID, geometry: PageGeometry, edge: Int) throws -> ReaderRenderRequest {
        let geometry = try geometry.validated()
        let box = ReaderPageTransform.visibleBox(geometry)
        guard !box.isEmpty, !box.isNull, box.width.isFinite, box.height.isFinite else {
            throw OperationError(code: .unsupportedContent)
        }
        let rotated = geometry.rotationDegrees == 90 || geometry.rotationDegrees == 270
        let width = rotated ? box.height : box.width, height = rotated ? box.width : box.height
        let scale = CGFloat(edge) / max(width, height)
        let result = ReaderRenderRequest(pageID: page, pixelWidth: max(1, Int((width * scale).rounded())),
            pixelHeight: max(1, Int((height * scale).rounded())))
        try result.validate()
        return result
    }
    @concurrent static func image(_ value: ReaderRenderPage) async throws -> CGImage {
        let request = value.result.request
        try request.validate(); try Task.checkCancellation()
        guard value.rgba.count == request.byteCount, value.result.bytesPerRow == request.bytesPerRow,
              let provider = CGDataProvider(data: value.rgba as CFData),
              let image = CGImage(width: request.pixelWidth, height: request.pixelHeight, bitsPerComponent: 8,
                bitsPerPixel: 32, bytesPerRow: request.bytesPerRow, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            throw OperationError(code: .verificationFailed)
        }
        return image
    }
    static func region(_ bounds: PDFRect, geometry: PageGeometry, target: CGRect) -> CGRect? {
        let clipped = CGRect(x: bounds.x, y: bounds.y, width: bounds.width, height: bounds.height)
            .intersection(ReaderPageTransform.visibleBox(geometry))
        guard !clipped.isEmpty, !clipped.isNull,
              let a = try? ReaderPageTransform.point(.init(x: clipped.minX, y: clipped.minY), geometry: geometry, in: target),
              let b = try? ReaderPageTransform.point(.init(x: clipped.maxX, y: clipped.maxY), geometry: geometry, in: target) else { return nil }
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }
}

@MainActor struct PagesRasterView: View {
    let image: CGImage
    let geometry: PageGeometry
    var bounds: [PDFRect] = []
    var body: some View {
        GeometryReader { proxy in
            let scale = min(proxy.size.width / CGFloat(image.width), proxy.size.height / CGFloat(image.height))
            let width = CGFloat(image.width) * scale, height = CGFloat(image.height) * scale
            let target = CGRect(x: (proxy.size.width - width) / 2, y: (proxy.size.height - height) / 2, width: width, height: height)
            Image(decorative: image, scale: 1).resizable().frame(width: width, height: height)
                .position(x: target.midX, y: target.midY)
            Path { path in
                for rect in bounds { if let region = PagesRaster.region(rect, geometry: geometry, target: target) { path.addRect(region) } }
            }
            .stroke(.orange, style: StrokeStyle(lineWidth: 2, dash: [6, 3]))
        }
        .accessibilityHidden(true)
    }
}

/// A single comparison tile is revision/hash/geometry-bound. SwiftUI owns its
/// cancellation and discards a result after selection, revision or view changes.
@MainActor struct ComparisonPageTile: View {
    let source: CompareSource
    let page: ComparePage
    let bounds: [PDFRect]
    let window: ReaderWindowState
    @State private var image: CGImage?
    @State private var error: String?
    var body: some View {
        VStack {
            if let image { PagesRasterView(image: image, geometry: page.geometry, bounds: bounds) }
            else if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            else { ProgressView("Rendering page…") }
            Text(bounds.isEmpty ? "No reported change region" : bounds.map { "x \($0.x), y \($0.y), width \($0.width), height \($0.height) pt" }.joined(separator: "; "))
                .font(.caption).textSelection(.enabled)
                .accessibilityLabel("Reported regions in unrotated PDF coordinates")
        }
        .frame(minHeight: 220, maxHeight: 460)
        .task(id: source.identity.contentHash + page.pageID.rawValue.uuidString) {
            image = nil; error = nil
            guard let service = window.application.service else { return }
            do {
                let request = try PagesRaster.request(page: page.pageID, geometry: page.geometry, edge: 768)
                let raster = try await service.renderPage(session: source.binding.sessionID, revision: source.binding.revisionID, viewport: request)
                guard raster.result.revision.contentHash == source.identity.contentHash, raster.result.geometry == page.geometry else {
                    throw OperationError(code: .revisionConflict)
                }
                let made = try await PagesRaster.image(raster)
                try Task.checkCancellation(); image = made
            } catch {
                if !Task.isCancelled { self.error = ReaderWindowState.message(for: error); window.application.recordFailure(error) }
            }
        }
    }
}
