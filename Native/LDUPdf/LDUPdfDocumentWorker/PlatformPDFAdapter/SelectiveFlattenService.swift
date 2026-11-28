import CoreGraphics
import CryptoKit
import Foundation
import ObjectiveC
import PDFKit

nonisolated enum SelectiveFlattenService {
    private struct Target {
        let value: FlattenTarget
        let page: Int
        let identity: UUID

        var key: String { "\(value.kind.rawValue):\(identity.uuidString)" }

        var bridge: [String: Any] {
            var row: [String: Any] = ["key": key, "page": page]
            row["field"] = value.field
            return row
        }
    }

    private struct Raster {
        let width: Int
        let height: Int
        let pixels: Data
    }

    private static var failure: OperationError { OperationError(code: .verificationFailed) }

    static func flatten(_ command: FlattenSelectionCommand, in source: Data, revision: RevisionBinding,
                        manifest: PageManifest, byteLimit: Int64, safePoint: @escaping () throws -> Void) throws -> Data {
        guard command.consent.revisionID == revision.revisionID else { throw OperationError(code: .revisionConflict) }
        guard command.selection == command.consent.selection, !command.selection.isEmpty,
              command.consent.acknowledgedLoss == .editability, command.appearance == .exactStored else {
            throw OperationError(code: .fidelityRequiresReview)
        }
        _ = try manifest.validated()
        let pages = Dictionary(uniqueKeysWithValues: manifest.pageIDs.enumerated().map { ($0.element, $0.offset) })
        let targets = try command.selection.map { target in
            guard let page = pages[target.pageID], let identity = target.widgetID ?? target.annotationID else {
                throw OperationError(code: .revisionConflict)
            }
            return Target(value: target, page: page, identity: identity)
        }
        guard Set(targets.map(\.key)).count == targets.count else { throw OperationError(code: .unsupportedContent) }
        try safePoint()
        let prepared = try prepare(source, targets: targets, revision: revision, pages: pages.count, safePoint: safePoint)
        guard let candidate = prepared["candidatePDF"] as? Data, !candidate.isEmpty,
              let proofs = prepared["proofs"] as? [[String: Any]],
              let ordinals = prepared["ordinals"] as? [String: Int], ordinals.count == targets.count else { throw failure }
        guard Int64(candidate.count) <= byteLimit else { throw OperationError(code: .resourceLimit) }
        let affected = Dictionary(grouping: targets, by: \.page)
        try verifyAnnotations(source: source, candidate: candidate, affected: affected, ordinals: ordinals,
                              revision: revision, pageCount: pages.count, safePoint: safePoint)
        try verifyRendering(source: source, candidate: candidate, proofs: proofs,
                            affected: affected.mapValues(\.count), safePoint: safePoint)
        try safePoint()
        return candidate
    }

    private static func prepare(_ source: Data, targets: [Target], revision: RevisionBinding,
                                pages: Int, safePoint: @escaping () throws -> Void) throws -> NSDictionary {
        let selector = NSSelectorFromString("prepare:")
        guard let bridge = NSClassFromString("LDUPdfTypedFlatten"),
              let method = class_getClassMethod(bridge, selector) else { throw failure }
        typealias Prepare = @convention(c) (AnyObject, Selector, NSDictionary) -> Unmanaged<NSDictionary>?
        let invoke = unsafeBitCast(method_getImplementation(method), to: Prepare.self)
        let poll: @convention(block) () -> Bool = {
            do { try safePoint(); return true } catch { return false }
        }
        let arguments: NSDictionary = ["bytes": source, "selection": targets.map(\.bridge), "pageCount": pages,
            "revision": revision.revisionID.rawValue.uuidString, "hash": revision.contentHash, "poll": poll as AnyObject]
        let result = invoke(bridge as AnyObject, selector, arguments)?.takeUnretainedValue()
        try safePoint()
        guard let result else { throw failure }
        switch result["error"] as? Int {
        case nil: return result
        case 2: throw OperationError(code: .resourceLimit)
        case 5: throw OperationError(code: .unsupportedContent)
        case 8: throw OperationError(code: .permissionDenied)
        default: throw failure
        }
    }

    private static func verifyAnnotations(source: Data, candidate: Data, affected: [Int: [Target]],
                                          ordinals: [String: Int], revision: RevisionBinding, pageCount: Int,
                                          safePoint: () throws -> Void) throws {
        guard let original = PDFDocument(data: source), let reopened = PDFDocument(data: candidate),
              original.pageCount == pageCount, reopened.pageCount == pageCount else { throw failure }
        var identities = Set<UUID>()
        for pageIndex in 0..<pageCount {
            try safePoint()
            guard let originalPage = original.page(at: pageIndex), let reopenedPage = reopened.page(at: pageIndex) else { throw failure }
            let before = originalPage.annotations, after = reopenedPage.annotations
            let selected = affected[pageIndex] ?? []
            var removed = Set<Int>()
            for target in selected {
                guard let index = ordinals[target.key], before.indices.contains(index), removed.insert(index).inserted else { throw failure }
                let annotation = before[index]
                switch target.value.kind {
                case .widget:
                    guard isWidget(annotation) else { throw failure }
                case .annotation:
                    guard !isWidget(annotation), annotationIdentity(annotation, revision, pageIndex, index) == target.identity else {
                        throw failure
                    }
                }
            }
            guard after.count == before.count - removed.count else { throw failure }
            var indexAfter = 0
            for (index, annotation) in before.enumerated() {
                try safePoint()
                guard identities.insert(annotationIdentity(annotation, revision, pageIndex, index)).inserted else {
                    throw OperationError(code: .revisionConflict)
                }
                guard !removed.contains(index) else { continue }
                let survivor = after[indexAfter]
                guard survivor.type == annotation.type, survivor.bounds == annotation.bounds,
                      annotationName(survivor) == annotationName(annotation), survivor.contents == annotation.contents,
                      survivor.shouldPrint == annotation.shouldPrint, survivor.shouldDisplay == annotation.shouldDisplay,
                      !isWidget(annotation) || (survivor.fieldName == annotation.fieldName
                        && survivor.widgetStringValue == annotation.widgetStringValue) else { throw failure }
                indexAfter += 1
            }
        }
    }

    static func isWidget(_ annotation: PDFAnnotation) -> Bool {
        annotation.type == "Widget" || annotation.type == "/Widget"
    }

    private static func annotationName(_ annotation: PDFAnnotation) -> String? {
        annotation.value(forAnnotationKey: .name) as? String
    }

    static func annotationIdentity(_ annotation: PDFAnnotation, _ revision: RevisionBinding, _ page: Int, _ index: Int) -> UUID {
        annotationIdentity(name: annotationName(annotation), revisionHash: revision.contentHash, pageIndex: page, ordinal: index)
    }

    static func annotationIdentity(name: String?, revisionHash: String, pageIndex: Int, ordinal: Int) -> UUID {
        if let name, let identity = UUID(uuidString: name) { return identity }
        let digest = Array(SHA256.hash(data: Data("\(revisionHash):\(pageIndex):\(ordinal)".utf8)))
        return UUID(uuid: (digest[0], digest[1], digest[2], digest[3], digest[4], digest[5], digest[6], digest[7],
                           digest[8], digest[9], digest[10], digest[11], digest[12], digest[13], digest[14], digest[15]))
    }

    private static func verifyRendering(source: Data, candidate: Data, proofs: [[String: Any]], affected: [Int: Int],
                                        safePoint: () throws -> Void) throws {
        guard let before = pdf(source), let after = pdf(candidate), proofs.count == affected.count else { throw failure }
        var seen = Set<Int>()
        var pixelBudget = 32 * 1024 * 1024
        for proof in proofs {
            try safePoint()
            guard let page = proof["page"] as? Int, seen.insert(page).inserted, let count = affected[page],
                  let sourcePage = before.page(at: page + 1), let candidatePage = after.page(at: page + 1),
                  let overlayPDF = proof["overlayPDF"] as? Data, let overlay = pdf(overlayPDF), overlay.numberOfPages == 1,
                  let overlayPage = overlay.page(at: 1), let boxes = proof["rectangles"] as? [[Double]], boxes.count == count else {
                throw failure
            }
            let bounds = sourcePage.getBoxRect(.mediaBox)
            guard bounds == candidatePage.getBoxRect(.mediaBox), bounds == overlayPage.getBoxRect(.mediaBox),
                  bounds.width.isFinite, bounds.height.isFinite, bounds.width > 0, bounds.height > 0 else { throw failure }
            let scale = min(2, 1_536 / max(bounds.width, bounds.height))
            let width = max(1, Int(ceil(bounds.width * scale))), height = max(1, Int(ceil(bounds.height * scale)))
            pixelBudget -= width * height
            guard pixelBudget >= 0 else { throw OperationError(code: .resourceLimit) }
            let rectangles = try boxes.map { coordinates -> CGRect in
                guard coordinates.count == 4, coordinates.allSatisfy(\.isFinite),
                      coordinates[2] > coordinates[0], coordinates[3] > coordinates[1] else { throw failure }
                let rect = CGRect(x: coordinates[0], y: coordinates[1], width: coordinates[2] - coordinates[0],
                                  height: coordinates[3] - coordinates[1])
                guard bounds.contains(rect) else { throw failure }
                return rect
            }
            let base = try raster(bounds, scale: scale, width: width, height: height, pages: [sourcePage], safePoint: safePoint)
            let expected = try raster(bounds, scale: scale, width: width, height: height, pages: [sourcePage, overlayPage], safePoint: safePoint)
            let actual = try raster(bounds, scale: scale, width: width, height: height, pages: [candidatePage], safePoint: safePoint)
            try compare(base, expected, actual, bounds: bounds, scale: scale, rectangles: rectangles, safePoint: safePoint)
        }
    }

    private static func pdf(_ bytes: Data) -> CGPDFDocument? {
        guard let provider = CGDataProvider(data: bytes as CFData) else { return nil }
        return CGPDFDocument(provider)
    }

    private static func raster(_ bounds: CGRect, scale: CGFloat, width: Int, height: Int, pages: [CGPDFPage],
                               safePoint: () throws -> Void) throws -> Raster {
        try safePoint()
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let surface = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = surface.data else { throw failure }
        surface.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        surface.fill(CGRect(x: 0, y: 0, width: width, height: height))
        surface.scaleBy(x: scale, y: scale)
        surface.translateBy(x: -bounds.minX, y: -bounds.minY)
        for page in pages {
            try safePoint()
            surface.saveGState()
            surface.drawPDFPage(page)
            surface.restoreGState()
        }
        return Raster(width: width, height: height, pixels: Data(bytes: pixels, count: width * height * 4))
    }

    private static func compare(_ base: Raster, _ expected: Raster, _ actual: Raster, bounds: CGRect,
                                scale: CGFloat, rectangles: [CGRect], safePoint: () throws -> Void) throws {
        let regions = rectangles.map { rect in
            CGRect(x: (rect.minX - bounds.minX) * scale, y: (rect.minY - bounds.minY) * scale,
                   width: rect.width * scale, height: rect.height * scale).integral
        }
        var visible = Set<Int>()
        try base.pixels.withUnsafeBytes { (baseBytes: UnsafeRawBufferPointer) in
            try expected.pixels.withUnsafeBytes { (expectedBytes: UnsafeRawBufferPointer) in
                try actual.pixels.withUnsafeBytes { (actualBytes: UnsafeRawBufferPointer) in
                    for row in 0..<base.height {
                        if row.isMultiple(of: 32) { try safePoint() }
                        for column in 0..<base.width {
                            let offset = (row * base.width + column) * 4
                            var changed = false
                            for channel in offset..<(offset + 4) {
                                guard expectedBytes[channel] == actualBytes[channel] else { throw failure }
                                changed = changed || baseBytes[channel] != actualBytes[channel]
                            }
                            if changed {
                                let point = CGPoint(x: CGFloat(column) + 0.5, y: CGFloat(base.height - 1 - row) + 0.5)
                                let covering = regions.indices.filter { regions[$0].contains(point) }
                                guard !covering.isEmpty else { throw failure }
                                visible.formUnion(covering)
                            }
                        }
                    }
                }
            }
        }
        guard visible.count == regions.count else { throw failure }
    }
}
