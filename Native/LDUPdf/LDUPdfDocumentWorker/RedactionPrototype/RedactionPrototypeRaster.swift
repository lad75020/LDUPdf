import CoreGraphics
import Foundation

/// One owned page buffer. No image snapshot or encoding exists before sanitation.
nonisolated enum RedactionPrototypeRaster {
    typealias Work = RedactionPrototypeWork
    typealias Failure = RedactionPrototypeError

    static func render(_ page: CGPDFPage, plan: RedactionPrototypePagePlan,
                       settings: RedactionPrototypeRenderSettings,
                       safePoint: () throws -> Void,
                       sanitized: () throws -> Void) throws -> [UInt8] {
        let pixels = try Work.multiply(plan.width, plan.height)
        let rgbaBytes = try Work.multiply(pixels, 4)
        let rowBytes = try Work.multiply(plan.width, 4)
        try safePoint()
        var storage = [UInt8](repeating: 0, count: rgbaBytes)
        // The CGContext dies at this closure boundary; it never snapshots storage.
        try storage.withUnsafeMutableBytes { bytes in
            let created = try RuntimeRasterWork.native(safePoint) {
                CGContext(data: bytes.baseAddress, width: plan.width, height: plan.height,
                    bitsPerComponent: 8, bytesPerRow: rowBytes, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
            }
            guard let context = created else { throw Failure.resourceLimit }
            let target = CGRect(x: 0, y: 0, width: CGFloat(plan.width), height: CGFloat(plan.height))
            context.setShouldAntialias(false)
            context.setAllowsAntialiasing(false)
            context.interpolationQuality = .none
            let color = settings.background
            context.setFillColor(red: CGFloat(color.red) / 255, green: CGFloat(color.green) / 255,
                                 blue: CGFloat(color.blue) / 255, alpha: 1)
            try safePoint()
            context.fill(target)
            // Scale the admitted point-space crop explicitly. Native box fitting
            // alone centers an unscaled page when this runtime's target grows.
            let scale = CGFloat(settings.dpi / 72)
            context.scaleBy(x: scale, y: scale)
            let pointTarget = CGRect(x: 0, y: 0, width: plan.geometry.output.widthPoints,
                                     height: plan.geometry.output.heightPoints)
            context.concatenate(page.getDrawingTransform(.cropBox, rect: pointTarget, rotate: 0, preserveAspectRatio: true))
            try safePoint()
            context.drawPDFPage(page)
            context.flush()
            try safePoint()
            // Half-open top-left rows match the pinned native bitmap controls.
            for mask in plan.masks {
                for y in mask.y..<(mask.y + mask.height) {
                    try safePoint()
                    for x in mask.x..<(mask.x + mask.width) {
                        let i = y * rowBytes + x * 4 // products bounded before allocation.
                        bytes[i] = mask.fill.red
                        bytes[i + 1] = mask.fill.green
                        bytes[i + 2] = mask.fill.blue
                        bytes[i + 3] = 255
                    }
                }
            }
        }
        // Compact in place only AFTER destructive masks and context release.
        // Capacity remains charged at 4*pixels; there is no unmasked RGB copy.
        try storage.withUnsafeMutableBytes { bytes in
            for y in 0..<plan.height {
                try safePoint()
                for x in 0..<plan.width {
                    let source = (y * plan.width + x) * 4
                    let destination = (y * plan.width + x) * 3
                    guard bytes[source + 3] == 255 else { throw Failure.unsupportedSource }
                    bytes[destination] = bytes[source]
                    bytes[destination + 1] = bytes[source + 1]
                    bytes[destination + 2] = bytes[source + 2]
                }
            }
        }
        storage.removeLast(pixels)
        try safePoint()
        try sanitized()
        return storage
    }
}