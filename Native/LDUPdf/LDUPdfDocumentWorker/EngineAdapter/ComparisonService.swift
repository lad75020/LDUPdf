import CoreGraphics
import Foundation
import PDFKit

/// Read-only, synchronous producer on the existing native lane. No SDK owner,
/// raster cache, revision mutation or publication authority escapes this call.
nonisolated enum ComparisonService {
    private enum Limits {
        static let pages = 1_000, pageUnits = 1_000_000, totalUnits = 4_000_000
        static let dimension = 512, pixels = 512 * 512
        static let pairCells = 1_000_000, workspaceCells = 1_002_001
    }
    private struct Signal {
        let geometry: PageGeometry
        let units: [UInt16]
        let textDigest: String
        let rasterDigest: String
        // Constant-cost DP signature. Exact UTF16 is checked again before an
        // unchanged row is emitted; hashes never replace that predicate.
        func anchor(_ other: Self) -> Bool {
            geometry == other.geometry && textDigest == other.textDigest && rasterDigest == other.rasterDigest
        }
        func unchanged(_ other: Self) -> Bool { anchor(other) && units == other.units }
    }
    private struct Observation {
        let source: CompareSource
        let signals: [Signal]
    }

    static func execute(_ request: FoundationStageRequest, bytes: [Data], credential: EphemeralPDFCredential?,
                        safePoint: () throws -> Void, nativeEntered: (() -> Void)? = nil) throws -> CompareResult {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        try safePoint()
        try request.validate()
        guard request.phase == .compare, let maps = request.comparisonManifests,
              bytes.count == request.transport.sources.count else { throw OperationError(code: .verificationFailed) }
        return try autoreleasepool {
            // Inspect encryption without trying a password on plain documents.
            // The single ephemeral secret cannot express two independent grants.
            var encrypted: [Bool] = []
            for index in bytes.indices {
                try safePoint()
                let protected = try autoreleasepool {
                    guard let document = PDFDocument(data: bytes[index]) else { throw OperationError(code: .invalidPDF) }
                    if index == 0 { nativeEntered?(); try safePoint() }
                    return document.isEncrypted
                }
                encrypted.append(protected)
                try safePoint()
            }
            guard encrypted.filter({ $0 }).count <= 1 else { throw OperationError(code: .unsupportedContent) }
            var inspections: [FoundationStageInspection] = [], observedSources: [CompareSource] = []
            for index in bytes.indices {
                try safePoint()
                let inspection = try PDFEngine.inspectComparison(bytes[index], source: request.transport.sources[index],
                    manifest: maps[index], credential: encrypted[index] ? credential : nil, safePoint: safePoint)
                // Fresh trusted authored/native policy for EVERY input, before
                // extracting either input. Owner authentication cannot waive /P.
                try inspection.inspection.permissions.authorize(.copy)
                inspections.append(inspection.inspection)
                observedSources.append(inspection.observation)
                try safePoint()
            }
            var observations: [Observation] = [], totalUnits = 0
            for index in bytes.indices {
                try safePoint()
                observations.append(try observe(bytes[index], source: request.transport.sources[index], manifest: maps[index],
                    inspection: inspections[index], credential: encrypted[index] ? credential : nil,
                    totalUnits: &totalUnits, safePoint: safePoint))
                try safePoint()
            }
            for index in observations.indices {
                guard observations[index].source == observedSources[index] else { throw OperationError(code: .verificationFailed) }
            }
            let left = observations[0], right = observations[observations.count - 1]
            try safePoint()
            let rows = try align(left, right, safePoint: safePoint)
            try safePoint()
            let result = CompareResult(left: left.source, right: right.source, alignment: .pageTextRenderHeuristic,
                limitations: CompareLimitation.allCases, pages: rows)
            try result.validate(for: request.transport.operation)
            try result.validate(left: observedSources[0], right: observedSources[observedSources.count - 1])
            // Bounded value arrays above make encoding finite; the actual wire
            // envelope is separately capped by the owning job before success.
            guard try JSONEncoder().encode(result).count <= WorkerTransportCodec.maximumWireBytes else {
                throw OperationError(code: .resourceLimit)
            }
            try safePoint()
            return result
        }
    }

    private static func observe(_ bytes: Data, source: WorkerSourceDescriptor, manifest: PageManifest,
                                inspection: FoundationStageInspection, credential: EphemeralPDFCredential?,
                                totalUnits: inout Int, safePoint: () throws -> Void) throws -> Observation {
        try safePoint()
        return try autoreleasepool {
            let document = try PDFKitStage.authenticated(bytes, credential: credential)
            try inspection.permissions.authorize(.copy)
            guard document.allowsCopying else { throw OperationError(code: .permissionDenied) }
            guard document.pageCount <= Limits.pages else { throw OperationError(code: .resourceLimit) }
            guard document.pageCount == manifest.pageIDs.count, document.pageCount == inspection.pageCount else {
                throw OperationError(code: .verificationFailed)
            }
            var signals: [Signal] = [], pages: [ComparePage] = []
            for index in manifest.pageIDs.indices {
                try safePoint()
                let signal = try autoreleasepool {
                    guard let page = document.page(at: index), let ref = page.pageRef else {
                        throw OperationError(code: .invalidPDF)
                    }
                    func rect(_ r: CGRect) -> PDFRect { PDFRect(x: r.minX, y: r.minY, width: r.width, height: r.height) }
                    let geometry = try PageGeometry(mediaBox: rect(ref.getBoxRect(.mediaBox)),
                        cropBox: rect(ref.getBoxRect(.cropBox)), rotationDegrees: Int(ref.rotationAngle)).validated()
                    try safePoint()
                    // Count BEFORE asking PDFKit to allocate the extracted String.
                    let count = page.numberOfCharacters
                    guard count >= 0, count <= Limits.pageUnits, totalUnits <= Limits.totalUnits - count else {
                        throw OperationError(code: .resourceLimit)
                    }
                    try safePoint()
                    let text = page.string
                    try safePoint()
                    guard text != nil || count == 0 else { throw OperationError(code: .unsupportedContent) }
                    let utf16 = (text ?? "").utf16
                    let length = utf16.count
                    guard length <= Limits.pageUnits, totalUnits <= Limits.totalUnits - length else {
                        throw OperationError(code: .resourceLimit)
                    }
                    // No truncation, normalization or canonical String equality.
                    // Ambiguous character-index coverage is outside this profile.
                    guard length == count else { throw OperationError(code: .unsupportedContent) }
                    let units = Array(utf16)
                    totalUnits += length
                    var exactBytes = Data(capacity: length * 2)
                    for (offset, unit) in units.enumerated() {
                        if offset % 4_096 == 0 { try safePoint() }
                        exactBytes.append(UInt8(truncatingIfNeeded: unit >> 8))
                        exactBytes.append(UInt8(truncatingIfNeeded: unit))
                    }
                    let textDigest = ReceiverCapabilities.hash(exactBytes)
                    try safePoint()
                    let size = try sampleSize(geometry)
                    // One raster lives only in this page scope. Saved AP/widget/
                    // Link borders follow the existing approved reader adapter;
                    // unsupported or encrypted AP profiles refuse, never resave.
                    let raster = try ReaderQueryService.renderSavedDisplay(bytes, page: ref, ordinal: index,
                        pageCount: document.pageCount, encrypted: document.isEncrypted,
                        request: ReaderRenderRequest(pageID: manifest.pageIDs[index], pixelWidth: size.0, pixelHeight: size.1),
                        safePoint: safePoint)
                    try safePoint()
                    let digest = ReceiverCapabilities.hash(raster)
                    try safePoint()
                    return Signal(geometry: geometry, units: units, textDigest: textDigest, rasterDigest: digest)
                }
                signals.append(signal)
                pages.append(ComparePage(pageID: manifest.pageIDs[index], geometry: signal.geometry))
                try safePoint()
            }
            let actual = CompareSource(binding: OperationSourceBinding(sessionID: source.sessionID, revisionID: source.revision.revisionID),
                identity: source.identity, pages: pages)
            try actual.validate()
            try safePoint()
            return Observation(source: actual, signals: signals)
        }
    }

    /// Fixed white-background device-RGB RGBA8 sampling; longest displayed crop
    /// edge is 512 pixels. Even a blank extraction is only an extraction/render
    /// observation, never a claim that the page has no semantic content.
    private static func sampleSize(_ geometry: PageGeometry) throws -> (Int, Int) {
        let crop = geometry.cropBox, turn = geometry.rotationDegrees % 180 != 0
        let width = turn ? crop.height : crop.width, height = turn ? crop.width : crop.height
        let longest = max(width, height)
        guard width.isFinite, height.isFinite, longest.isFinite, width > 0, height > 0 else {
            throw OperationError(code: .unsupportedContent)
        }
        let aspect = min(width, height) / longest
        guard aspect.isFinite, aspect > 0 else { throw OperationError(code: .resourceLimit) }
        let w = (width / longest * Double(Limits.dimension)).rounded(.up)
        let h = (height / longest * Double(Limits.dimension)).rounded(.up)
        guard w.isFinite, h.isFinite, w >= 1, h >= 1,
              w <= Double(Limits.dimension), h <= Double(Limits.dimension) else { throw OperationError(code: .resourceLimit) }
        let iw = Int(w), ih = Int(h)
        let sx = Double(iw) / width, sy = Double(ih) / height
        guard iw <= Limits.pixels / ih, sx.isFinite, sy.isFinite,
              (crop.x * max(sx, sy)).isFinite, (crop.y * max(sx, sy)).isFinite else {
            throw OperationError(code: .resourceLimit)
        }
        return (iw, ih)
    }

    /// Global monotone DP: maximize exact anchors FIRST, then minimize gap edits
    /// (gap substitution=1, insertion/deletion=1). Stable ties choose diagonal,
    /// then deletion, then insertion during reverse traceback. No UUID tie seed.
    private static func align(_ left: Observation, _ right: Observation,
                              safePoint: () throws -> Void) throws -> [ComparePageAlignment] {
        try safePoint()
        let n = left.signals.count, m = right.signals.count
        guard n > 0, m > 0, n <= Limits.pages, m <= Limits.pages,
              n <= Limits.pairCells / m, n + 1 <= Limits.workspaceCells / (m + 1) else {
            throw OperationError(code: .resourceLimit)
        }
        let stride = m + 1, cells = (n + 1) * stride
        // One exact anchor outweighs EVERY possible gap edit in this operation.
        let reward = n + m + 1
        var scores = [Int32](repeating: 0, count: cells)
        for i in 1...n { scores[i * stride] = -Int32(i) }
        for j in 1...m { scores[j] = -Int32(j) }
        for i in 1...n {
            try safePoint()
            for j in 1...m {
                if j % 64 == 0 { try safePoint() }
                let anchor = left.signals[i - 1].anchor(right.signals[j - 1])
                let diagonal = scores[(i - 1) * stride + j - 1] + (anchor ? Int32(reward) : -1)
                scores[i * stride + j] = max(diagonal, max(scores[(i - 1) * stride + j] - 1, scores[i * stride + j - 1] - 1))
            }
            try safePoint()
        }
        var i = n, j = m, rows: [ComparePageAlignment] = []
        rows.reserveCapacity(n + m)
        while i > 0 || j > 0 {
            try safePoint()
            if i > 0, j > 0 {
                let l = left.signals[i - 1], r = right.signals[j - 1]
                let diagonal = scores[(i - 1) * stride + j - 1] + (l.anchor(r) ? Int32(reward) : -1)
                if scores[i * stride + j] == diagonal {
                    let unchanged = l.unchanged(r)
                    rows.append(ComparePageAlignment(kind: unchanged ? .unchanged : .changed,
                        leftPageID: left.source.pages[i - 1].pageID, rightPageID: right.source.pages[j - 1].pageID,
                        leftBounds: unchanged ? [] : [l.geometry.cropBox], rightBounds: unchanged ? [] : [r.geometry.cropBox]))
                    i -= 1; j -= 1; continue
                }
            }
            if i > 0, j == 0 || scores[i * stride + j] == scores[(i - 1) * stride + j] - 1 {
                rows.append(ComparePageAlignment(kind: .deleted, leftPageID: left.source.pages[i - 1].pageID, rightPageID: nil,
                    leftBounds: [left.signals[i - 1].geometry.cropBox], rightBounds: []))
                i -= 1
            } else {
                guard j > 0 else { throw OperationError(code: .verificationFailed) }
                rows.append(ComparePageAlignment(kind: .inserted, leftPageID: nil, rightPageID: right.source.pages[j - 1].pageID,
                    leftBounds: [], rightBounds: [right.signals[j - 1].geometry.cropBox]))
                j -= 1
            }
        }
        try safePoint()
        return Array(rows.reversed())
    }
}
