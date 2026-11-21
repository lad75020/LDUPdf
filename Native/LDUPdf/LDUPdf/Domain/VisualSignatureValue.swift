import Foundation

/// Reusable US3/US6 visual intent, not an AcroForm signature, certificate,
/// persisted asset or file/font authority. Keep the intrinsic editable base.
nonisolated struct VisualSignatureValue: Sendable, Equatable {
    let mark: ReviewVisualMark
    init(mark: ReviewVisualMark) throws(OperationError) {
        try mark.validate(); self.mark = mark
    }

    /// Drawn marks use intrinsic user units, NOT page coordinates. Uniform
    /// aspect-fit into the placement inset by 2 points; no shear/reflection.
    /// Degenerate axes get a centered one-unit intrinsic extent (a horizontal
    /// line is valid). No stroke or source point is clipped or overwritten.
    func placedStrokes(in bounds: PDFRect) throws(OperationError) -> [[PDFPoint]] {
        try ReviewAdmission.rect(bounds)
        guard bounds.width > 4, bounds.height > 4, case .drawn(let strokes) = mark else {
            throw OperationError(code: .unsupportedContent)
        }
        try mark.validate()
        let points = strokes.flatMap { $0 }
        guard let minX = points.map(\.x).min(), let maxX = points.map(\.x).max(),
              let minY = points.map(\.y).min(), let maxY = points.map(\.y).max() else {
            throw OperationError(code: .unsupportedContent)
        }
        let width = max(1, maxX - minX), height = max(1, maxY - minY)
        let centerX = minX + (maxX - minX) / 2, centerY = minY + (maxY - minY) / 2
        let scale = min((bounds.width - 4) / width, (bounds.height - 4) / height)
        guard scale.isNormal, scale >= 1e-6, scale <= 1e6, (scale * scale).isNormal else {
            throw OperationError(code: .unsupportedContent)
        }
        let output = strokes.map { stroke in stroke.map { point in
            PDFPoint(x: bounds.x + bounds.width / 2 + (point.x - centerX) * scale,
                     y: bounds.y + bounds.height / 2 + (point.y - centerY) * scale)
        } }
        for point in output.flatMap({ $0 }) {
            try ReviewAdmission.point(point)
            guard ReviewAdmission.contains(bounds, point) else { throw OperationError(code: .unsupportedContent) }
        }
        return output
    }
}
