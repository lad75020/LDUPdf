import CoreGraphics
import Foundation

nonisolated struct RedactionPrototypePagePlan {
    let geometry: RedactionPrototypePageGeometry
    let width: Int
    let height: Int
    let masks: [RuntimeRasterMask]
}

/// Raw dictionary geometry is admitted before ANY effective box/transform access.
/// Only this synchronous scope owns the source document; plans contain values only.
nonisolated enum RedactionPrototypeSource {
    typealias Failure = RedactionPrototypeError
    typealias Work = RedactionPrototypeWork

    static func withDocument<T>(_ source: Data, request: RedactionPrototypeRequest,
                                safePoint: () throws -> Void,
                                body: (CGPDFDocument, [RedactionPrototypePagePlan]) throws -> T) throws -> T {
        try Work.validate(source, request: request, safePoint: safePoint)
        return try autoreleasepool {
            let provider = try RuntimeRasterWork.native(safePoint) { CGDataProvider(data: source as CFData) }
            guard let provider else { throw Failure.invalidPDF }
            let opened = try RuntimeRasterWork.native(safePoint) { CGPDFDocument(provider) }
            guard let document = opened else { throw Failure.invalidPDF }
            guard !document.isEncrypted else { throw Failure.unsupportedSource }
            // Identify encrypted inputs before the intentionally narrow raw-source
            // grammar; no native page tree, box or rendering is accessed yet.
            let geometry = try RedactionPrototypeInput.admit(source, request: request, safePoint: safePoint)
            let count = document.numberOfPages
            guard count > 0 else { throw Failure.invalidPDF }
            guard count <= min(request.limits.maximumPages, request.limits.verification.maximumPages) else { throw Failure.resourceLimit }
            guard count == request.pageIDs.count else { throw Failure.invalidRequest }
            try sourceSubset(document, safePoint: safePoint)
            var plans: [RedactionPrototypePagePlan] = []
            var pixels = 0
            var pngBytes = 0
            guard 2 + count * 3 <= request.limits.verification.maximumObjects else { throw Failure.resourceLimit }
            for index in 0..<count {
                try safePoint()
                guard let page = document.page(at: index + 1) else { throw Failure.invalidPDF }
                let plan = try plan(page, geometry: geometry[index], request: request, safePoint: safePoint)
                pixels = try Work.add(pixels, Work.multiply(plan.width, plan.height))
                guard pixels <= min(request.limits.maximumTotalPixels, request.limits.verification.maximumTotalPixels) else { throw Failure.resourceLimit }
                pngBytes = try Work.add(pngBytes, RedactionPrototypePNG.byteCount(width: plan.width, height: plan.height))
                guard pngBytes <= request.limits.verification.maximumTotalPNGBytes else { throw Failure.resourceLimit }
                plans.append(plan)
            }
            try safePoint()
            return try body(document, plans)
        }
    }

    private static func plan(_ page: CGPDFPage, geometry: RedactionPrototypePageGeometry,
                             request: RedactionPrototypeRequest,
                             safePoint: () throws -> Void) throws -> RedactionPrototypePagePlan {
        guard let raw = page.dictionary else { throw Failure.invalidPDF }
        let output = geometry.output, crop = geometry.cropBox, media = geometry.mediaBox
        let scale = request.render.dpi / 72
        let width = Int(output.widthPoints * scale), height = Int(output.heightPoints * scale)
        let v = request.limits.verification
        guard width <= v.maximumDimension, height <= v.maximumDimension else { throw Failure.resourceLimit }
        let pixels = try Work.multiply(width, height)
        guard pixels <= min(request.limits.maximumPixelsPerPage, v.maximumPixelsPerPage),
              try Work.multiply(pixels, 3) <= v.maximumStreamBytes else { throw Failure.resourceLimit }
        let pngBytes = try RedactionPrototypePNG.byteCount(width: width, height: height)
        guard pngBytes <= v.maximumPNGBytesPerPage else { throw Failure.resourceLimit }
        try Work.rasterBudget(width: width, height: height, pngBytes: pngBytes, limits: v)
        let masks = try request.regions.filter { $0.pageID == geometry.pageID }.map {
            try mask($0.rect, output: output, width: width, height: height, settings: request.render)
        }
        guard masks.count <= v.maximumMasksPerPage else { throw Failure.resourceLimit }
        try annotations(raw, safePoint: safePoint)
        // Native effective geometry may now be compared, never used as admission.
        let effective = page.getBoxRect(.cropBox)
        guard effective == CGRect(x: crop.x, y: crop.y, width: crop.width, height: crop.height),
              page.getBoxRect(.mediaBox) == CGRect(x: media.x, y: media.y, width: media.width, height: media.height),
              page.rotationAngle == Int32(geometry.clockwiseRotation) else { throw Failure.unsupportedGeometry }
        return RedactionPrototypePagePlan(geometry: geometry, width: width, height: height, masks: masks)
    }

    private static func mask(_ r: RedactionPrototypeRect, output: RuntimeRasterGeometry,
                             width: Int, height: Int,
                             settings: RedactionPrototypeRenderSettings) throws -> RuntimeRasterMask {
        guard r.x <= output.widthPoints, r.y <= output.heightPoints,
              r.width <= output.widthPoints - r.x,
              r.height <= output.heightPoints - r.y else { throw Failure.invalidRequest }
        let scale = settings.dpi / 72, margin = settings.edgeMarginPixels
        // All conversions are now finite, positive, and <= 2*1440.
        let x = max(0, Int(floor(r.x * scale)) - margin)
        let y = max(0, Int(floor(r.y * scale)) - margin)
        let right = min(width, try Work.add(Int(ceil((r.x + r.width) * scale)), margin))
        let bottom = min(height, try Work.add(Int(ceil((r.y + r.height) * scale)), margin))
        return .init(x: x, y: y, width: right - x, height: bottom - y, fill: settings.fill)
    }

    private static func annotations(_ page: CGPDFDictionaryRef, safePoint: () throws -> Void) throws {
        var object: CGPDFObjectRef?
        guard CGPDFDictionaryGetObject(page, "Annots", &object) else { return }
        var array: CGPDFArrayRef?
        guard let object, CGPDFObjectGetValue(object, .array, &array), let array else { throw Failure.unsupportedSource }
        guard CGPDFArrayGetCount(array) <= 256 else { throw Failure.resourceLimit }
        for i in 0..<CGPDFArrayGetCount(array) {
            try safePoint()
            var d: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(array, i, &d), let d else { throw Failure.unsupportedSource }
            var flags: CGPDFInteger = 0
            guard CGPDFDictionaryGetInteger(d, "F", &flags), flags >= 0, flags & 2 == 2 else { throw Failure.unsupportedSource }
        }
    }

    private static func sourceSubset(_ document: CGPDFDocument, safePoint: () throws -> Void) throws {
        guard let catalog = document.catalog else { throw Failure.invalidPDF }
        var object: CGPDFObjectRef?
        guard !CGPDFDictionaryGetObject(catalog, "Perms", &object) else { throw Failure.unsupportedSource }
        guard CGPDFDictionaryGetObject(catalog, "AcroForm", &object) else { return }
        var form: CGPDFDictionaryRef?
        guard let object, CGPDFObjectGetValue(object, .dictionary, &form), let form else { throw Failure.unsupportedSource }
        var xfa: CGPDFObjectRef?
        guard !CGPDFDictionaryGetObject(form, "XFA", &xfa) else { throw Failure.unsupportedSource }
        var flags: CGPDFInteger = 0
        var sig: CGPDFObjectRef?
        if CGPDFDictionaryGetObject(form, "SigFlags", &sig) {
            guard CGPDFDictionaryGetInteger(form, "SigFlags", &flags), flags == 0 else { throw Failure.unsupportedSource }
        }
        var fields: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(form, "Fields", &fields), let fields else { throw Failure.unsupportedSource }
        var count = 0
        try inspectFields(fields, depth: 0, count: &count, safePoint: safePoint)
    }

    private static func inspectFields(_ fields: CGPDFArrayRef, depth: Int, count: inout Int,
                                      safePoint: () throws -> Void) throws {
        guard depth <= 16, CGPDFArrayGetCount(fields) <= 1_024 else { throw Failure.resourceLimit }
        for i in 0..<CGPDFArrayGetCount(fields) {
            try safePoint()
            count += 1
            guard count <= 1_024 else { throw Failure.resourceLimit }
            var field: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(fields, i, &field), let field else { throw Failure.unsupportedSource }
            var type: UnsafePointer<CChar>?
            if CGPDFDictionaryGetName(field, "FT", &type), let type, String(cString: type) == "Sig" { throw Failure.unsupportedSource }
            var kidsObject: CGPDFObjectRef?
            if CGPDFDictionaryGetObject(field, "Kids", &kidsObject) {
                var kids: CGPDFArrayRef?
                guard let kidsObject, CGPDFObjectGetValue(kidsObject, .array, &kids), let kids else { throw Failure.unsupportedSource }
                try inspectFields(kids, depth: depth + 1, count: &count, safePoint: safePoint)
            }
        }
    }
}