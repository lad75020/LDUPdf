import CoreGraphics

/// Exact rectangular region subtraction: bounding-union would hide undrawn holes.
/// Values only; no SDK handles. Caps prevent unbounded tiled-display bookkeeping.
nonisolated enum ReaderDrawCoverage {
    static func covers(_ required: CGRect, with drawn: [CGRect]) -> Bool {
        guard !required.isEmpty, !required.isNull, drawn.count <= 4096 else { return false }
        var remaining = [required]
        for tile in drawn {
            remaining = remaining.flatMap { subtract(tile, from: $0) }
            if remaining.isEmpty { return true }
            if remaining.count > 4096 { return false }
        }
        return false
    }

    private static func subtract(_ tile: CGRect, from rect: CGRect) -> [CGRect] {
        let hit = rect.intersection(tile)
        guard !hit.isNull, !hit.isEmpty else { return [rect] }
        return [
            CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: hit.minY - rect.minY),
            CGRect(x: rect.minX, y: hit.maxY, width: rect.width, height: rect.maxY - hit.maxY),
            CGRect(x: rect.minX, y: hit.minY, width: hit.minX - rect.minX, height: hit.height),
            CGRect(x: hit.maxX, y: hit.minY, width: rect.maxX - hit.maxX, height: hit.height)
        ].filter { !$0.isEmpty }
    }
}
