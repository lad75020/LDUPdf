import AppKit
import CoreGraphics
import CoreText
import CryptoKit
import Foundation
import ImageIO
import PDFKit
#if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
import XCTest
#endif
#if T042_TEST_HOST || T035_TEST_HOST
@testable import LDUPdf
#endif

/// No URL/path loader: a caller reads these fixed local bundle basenames.
/// A decoded ID or manifest never establishes file or licensing authority.
nonisolated struct ReviewAssetCatalog: Sendable {
    nonisolated struct Entry: Decodable, Sendable, Equatable {
        let id: String, kind: ReviewAssetKind, label: String, file: String, mime: String
        let width: Int, height: Int, byteCount: Int
        let sha256: String, upstreamPath: String, purpose: String
        init(from decoder: any Decoder) throws {
            let c = try FoundationValueAdmission.container(decoder, keys: ["id", "kind", "label", "file", "mime", "width", "height", "byteCount", "sha256", "upstreamPath", "purpose"])
            try WorkerTransportCodec.refuseNulls(c)
            id = try c.value(String.self, "id"); kind = try c.value(ReviewAssetKind.self, "kind")
            label = try c.value(String.self, "label"); file = try c.value(String.self, "file"); mime = try c.value(String.self, "mime")
            width = try c.value(Int.self, "width"); height = try c.value(Int.self, "height"); byteCount = try c.value(Int.self, "byteCount")
            sha256 = try c.value(String.self, "sha256"); upstreamPath = try c.value(String.self, "upstreamPath"); purpose = try c.value(String.self, "purpose")
        }
    }
    private nonisolated struct Manifest: Decodable, Sendable {
        let entries: [Entry]
        let licenseHash: String
        let licenseSize: Int
        init(from decoder: any Decoder) throws {
            let c = try FoundationValueAdmission.container(decoder, keys: ["schemaVersion", "repository", "tag", "commit", "credit", "license", "licenseURL", "licenseFile", "licenseSHA256", "licenseByteCount", "assets"])
            try WorkerTransportCodec.refuseNulls(c)
            guard try c.value(Int.self, "schemaVersion") == 1,
                  try c.value(String.self, "repository") == "https://github.com/jdecked/twemoji",
                  try c.value(String.self, "tag") == "v17.0.3",
                  try c.value(String.self, "commit") == "b6b55fef1e8636b540a6d016a4729ca8cdf2e60b",
                  try c.value(String.self, "credit") == "Twitter, Inc and other contributors",
                  try c.value(String.self, "license") == "CC-BY-4.0",
                  try c.value(String.self, "licenseURL") == "https://creativecommons.org/licenses/by/4.0/",
                  try c.value(String.self, "licenseFile") == "LICENSE-GRAPHICS.txt" else { throw OperationError(code: .unsupportedContent) }
            licenseHash = try c.value(String.self, "licenseSHA256"); licenseSize = try c.value(Int.self, "licenseByteCount")
            entries = try c.value([Entry].self, "assets")
            guard licenseHash == "8ae9438818c26e4873b91d8c6ad620526c011e27e125677f13031eda903f007c", licenseSize == 18524,
                  entries.count == 2 else { throw OperationError(code: .unsupportedContent) }
            for (index, entry) in entries.enumerated() {
                try ReviewAdmission.asset(entry.id, kind: entry.kind)
                let first = index == 0
                guard entry.id == (first ? "review.sticker.smile" : "review.stamp.check"), entry.kind == (first ? .sticker : .stamp),
                      entry.label == (first ? "Smile Sticker" : "Check Mark Stamp"),
                      entry.file == (first ? "sticker-smile.png" : "stamp-check.png"), entry.mime == "image/png",
                      entry.width == 72, entry.height == 72, entry.byteCount == (first ? 620 : 525),
                      entry.sha256 == (first ? "c7a2c052f383509ac9ec9da7f34cccc4c1d35040799426588c54a0d83cd9628f" : "e3cc2f7251c41ff1f4b2e07a3ccd074d21288160fbd9893f0f0e4fc62d2c63c5"),
                      entry.upstreamPath == (first ? "assets/72x72/1f642.png" : "assets/72x72/2705.png"),
                      entry.purpose == (first ? "Decorative smile sticker; no certification claim." : "Decorative check mark stamp; no approval or truth claim.") else {
                    throw OperationError(code: .unsupportedContent)
                }
            }
        }
    }
    let entries: [Entry]
    private init(_ manifest: Manifest) { entries = manifest.entries }
    static func decode(manifest: Data, license: Data) throws -> Self {
        guard !manifest.isEmpty, manifest.count <= 8192, license.count == 18524 else { throw OperationError(code: .resourceLimit) }
        let catalog = try JSONDecoder().decode(Manifest.self, from: manifest)
        guard hash(license) == catalog.licenseHash, license.count == catalog.licenseSize else { throw OperationError(code: .unsupportedContent) }
        return Self(catalog)
    }
    func select(id: String, kind: ReviewAssetKind, bytes: Data) throws -> ReviewBundledAsset {
        guard let entry = entries.first(where: { $0.id == id && $0.kind == kind }),
              bytes.count == entry.byteCount, Self.hash(bytes) == entry.sha256 else { throw OperationError(code: .unsupportedContent) }
        return ReviewBundledAsset(entry: entry, bytes: bytes)
    }
    static func bundled(id: String, kind: ReviewAssetKind) throws -> ReviewBundledAsset {
        // All names and limits are constants, independent of the decoded ID.
        func bytes(_ name: String, _ ext: String, limit: Int) throws -> Data {
            guard let url = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "ReviewAssets"),
                  let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0, size <= limit else {
                throw OperationError(code: .unsupportedContent)
            }
            let data = try Data(contentsOf: url)
            guard data.count == size else { throw OperationError(code: .verificationFailed) }; return data
        }
        let catalog = try decode(manifest: bytes("manifest", "json", limit: 8192), license: bytes("LICENSE-GRAPHICS", "txt", limit: 18524))
        switch (id,kind) {
        case ("review.sticker.smile",.sticker): return try catalog.select(id: id, kind: kind, bytes: bytes("sticker-smile","png",limit:620))
        case ("review.stamp.check",.stamp): return try catalog.select(id: id, kind: kind, bytes: bytes("stamp-check","png",limit:525))
        default: throw OperationError(code: .unsupportedContent)
        }
    }
    fileprivate static func hash(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
}

nonisolated struct ReviewBundledAsset: Sendable {
    let entry: ReviewAssetCatalog.Entry
    let bytes: Data
    fileprivate init(entry: ReviewAssetCatalog.Entry, bytes: Data) { self.entry = entry; self.bytes = bytes }
}

/// Synchronous component for the EXISTING worker/native lane. No dispatch,
/// global SDK owner, descriptor access, staging, publication or revision commit.
/// Only the observed selected annotation/AP is imported into the original.
/// The final result must pass the unchanged strict conservation proof.
nonisolated enum ReviewAssetService {
    #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
    // Only copied getter values reach the synchronous, native-lane test scope.
    // No observer exists in Release or outside an explicitly installed scope.
    nonisolated struct InkPathObservation: Sendable {
        nonisolated struct Path: Sendable {
            let elementKinds: [Int]
            let localPoints: [PDFPoint]?
        }
        let pageIndex: Int, annotationIndex: Int
        // origin, size, min and max are separate actual CGRect getter values.
        let savedBounds: [Double], producerBounds: [Double]
        let saved: [Path]?, producer: [Path]?
    }
    nonisolated private final class InkPathObserver {
        let receive: (InkPathObservation) -> Void
        init(_ receive: @escaping (InkPathObservation) -> Void) { self.receive = receive }
    }
    private static let inkPathObserverKey = "T041.B2.expectedObjectInkPaths"
    static func observingInkPathsForQualification(_ receive: @escaping (InkPathObservation) -> Void,
                                                 body: () throws -> Void) rethrows {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        let dictionary = Thread.current.threadDictionary
        precondition(dictionary[inkPathObserverKey] == nil)
        dictionary[inkPathObserverKey] = InkPathObserver(receive)
        defer { dictionary.removeObject(forKey: inkPathObserverKey) }
        try body()
    }
    private static func observeInkPathsForQualification(saved: PDFAnnotation, producer: PDFAnnotation,
                                                       page: Int, index: Int) {
        guard let observer = Thread.current.threadDictionary[inkPathObserverKey] as? InkPathObserver else { return }
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        func bounds(_ b: CGRect) -> [Double] {
            [b.origin.x,b.origin.y,b.size.width,b.size.height,b.minX,b.minY,b.maxX,b.maxY].map { Double($0) }
        }
        func paths(_ values: [NSBezierPath]?) -> [InkPathObservation.Path]? {
            values?.map { path in
                let kinds = (0..<path.elementCount).map { i in
                    var points = [NSPoint](repeating: .zero, count: 3)
                    return points.withUnsafeMutableBufferPointer { Int(path.element(at: i, associatedPoints: $0.baseAddress).rawValue) }
                }
                return .init(elementKinds: kinds, localPoints: pathPoints(path))
            }
        }
        let observation = InkPathObservation(pageIndex: page, annotationIndex: index,
            savedBounds: bounds(saved.bounds), producerBounds: bounds(producer.bounds),
            saved: paths(saved.paths), producer: paths(producer.paths))
        observer.receive(observation)
    }
    #endif
    nonisolated struct ProvisionalEdit: Sendable {
        let bytes: Data
        let baseRevisionID: RevisionID
        let affectedPageID: PageID
        let annotationID: UUID
        let signature: VisualSignatureValue?
        let assetSHA256: String?
        let bundledAssetID: String?
        let sourceSHA256: String
        let measurement: ReviewMeasurement?
    }
    static func mutate(_ bytes: Data, operation: OperationRequest, source: WorkerSourceDescriptor,
                       manifest: PageManifest, inspection: FoundationStageInspection, context: ReviewValidationContext,
                       asset: ReviewBundledAsset? = nil, resources: [SelectedAttachmentResource] = [],
                       captureCandidate: ((Data) -> Void)? = nil, captureImportedCandidate: ((Data) -> Void)? = nil,
                       safePoint: @escaping () throws -> Void) throws -> ProvisionalEdit {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        return try autoreleasepool {
            try safePoint()
            let prepared = try ReviewInventoryReader.prepare(bytes, operation: operation, source: source,
                manifest: manifest, inspection: inspection, resources: resources, safePoint: safePoint)
            guard case .review(let command) = operation.command else { throw unsupported() }
            // Retain compatibility with the quarantined component API, but the
            // supplied value cannot grant inventory or resource authority.
            guard context.inventory.sessionID == operation.sessionID,
                  context.inventory.revisionID == operation.expectedRevisionID,
                  context.permissions == inspection.permissions,
                  context.pages == prepared.context.pages,
                  context.attachmentResourceIDs == prepared.context.attachmentResourceIDs else { throw OperationError(code: .revisionConflict) }
            let context = prepared.context, native = prepared.document
            defer { withExtendedLifetime(native) {} }
            let pageID: PageID, annotationID: UUID, annotation: PDFAnnotation
            var signature: VisualSignatureValue?, assetHash: String?, measured: ReviewMeasurement?
            var typedPlacement: ReviewStageVerifier.FormsSignaturePlacement?, requestedStrokes: [[PDFPoint]]?
            switch command {
            case .measure(let page, let id, let kind, let calibration, let points):
                guard resources.isEmpty, asset == nil else { throw unsupported() }
                let measurement = try ReviewMeasurement(kind: kind, calibration: calibration, points: points)
                pageID = page; annotationID = id
                measured = measurement
                let bounds = measurementBounds(points)
                try admitBounds(bounds, page: page, context: context)
                let label = try measurementLabel(measurement)
                annotation = try ReviewMeasurementAnnotation(bounds: rect(bounds), points: points, closed: kind != .length, label: label)
            case .placeVisualSignature(let page, let id, let bounds, let mark),
                 .placeFormsVisualSignature(let page, let id, let bounds, let mark):
                guard resources.isEmpty, asset == nil else { throw unsupported() }
                let value = try VisualSignatureValue(mark: mark)
                pageID = page; annotationID = id; signature = value
                let placement: ReviewStageVerifier.FormsSignaturePlacement?
                if case .placeFormsVisualSignature = command {
                    guard let geometry = context.pages.first(where: { $0.pageID == page })?.geometry else {
                        throw OperationError(code: .revisionConflict)
                    }
                    let rotation = geometry.rotationDegrees
                    if rotation == 0 { placement = nil }
                    else { placement = try ReviewStageVerifier.FormsSignaturePlacement(bounds: rect(bounds), rotation: rotation) }
                } else { placement = nil }
                switch mark {
                case .typed(let text, let name):
                    if let placement {
                        guard name == "Helvetica" else { throw unsupported() }
                        annotation = try ReviewPracticalSignatureAnnotation(bounds: placement.logicalBounds, text: text)
                        typedPlacement = placement
                    } else { annotation = try typed(text, fontName: name, bounds: rect(bounds)) }
                case .drawn:
                    annotation = PDFAnnotation(bounds: rect(bounds), forType: .ink, withProperties: nil)
                    let strokes = if let placement { try placement.placedStrokes(value) }
                                  else { try value.placedStrokes(in: bounds) }
                    try addPaths(strokes, to: annotation)
                    requestedStrokes = strokes
                    annotation.color = NSColor(srgbRed:0,green:0,blue:0,alpha:1)
                    let border = PDFBorder(); border.lineWidth = 1; annotation.border = border
                }
            case .placeAsset(let page, let id, let bounds, let kind, let assetID):
                guard resources.isEmpty, let asset, asset.entry.id == assetID, asset.entry.kind == kind else { throw unsupported() }
                pageID = page; annotationID = id; assetHash = asset.entry.sha256
                let image = try decodeImage(asset)
                annotation = ReviewImageAnnotation(bounds: rect(bounds), image: image)
                annotation.contents = asset.entry.label
            case .addAttachment(let pageID, let id, let bounds, let resourceID, let name):
                guard asset == nil, resources.count == 1, let resource = resources.first,
                      resource.descriptor.resourceID == resourceID, context.attachmentResourceIDs == [resourceID],
                      Array(resource.descriptor.fileName.utf16) == Array(name.utf16),
                      resource.bytes.count <= LinkAttachmentWireAdmission.maximumInlineResourceBytes else { throw unsupported() }
                _ = try SelectedAttachmentResource(descriptor: resource.descriptor, bytes: resource.bytes)
                guard let pageIndex = manifest.pageIDs.firstIndex(of: pageID), let page = native.page(at: pageIndex) else { throw OperationError(code: .revisionConflict) }
                let index = page.annotations.count
                var cancellation: (any Error)?
                let checkpoint: () -> Bool = { do { try safePoint(); return true } catch { cancellation = error; return false } }
                let candidate: Data
                do {
                    candidate = try LDUPdfNativeStage.authorReviewAttachment(bytes, expectedFacts: prepared.facts, page: pageIndex,
                        annotationID: id.uuidString, fileName: name, payload: resource.bytes,
                        bounds: [bounds.x, bounds.y, bounds.x + bounds.width, bounds.y + bounds.height].map { NSNumber(value:$0) }, safePoint: checkpoint)
                } catch { if let cancellation { throw cancellation }; throw ReviewStageVerifier.failure(error) }
                #if DEBUG
                captureCandidate?(candidate)
                captureImportedCandidate?(candidate)
                #endif
                try T035Conservation.verify(source: bytes, candidate: candidate, pageIndex: pageIndex,
                    annotationIndex: index, operation: .add, safePoint: safePoint)
                try ReviewStageVerifier.attachment(candidate, page: pageIndex, index: index, id: id, bounds: rect(bounds),
                    name: name, payload: resource.bytes, safePoint: safePoint)
                try safePoint()
                return ProvisionalEdit(bytes: candidate, baseRevisionID: operation.expectedRevisionID, affectedPageID: pageID,
                    annotationID: id, signature: nil, assetSHA256: nil, bundledAssetID: nil,
                    sourceSHA256: source.revision.contentHash, measurement: nil)
            default: throw unsupported()
            }
            guard let pageIndex = manifest.pageIDs.firstIndex(of: pageID), let page = native.page(at: pageIndex) else {
                throw OperationError(code: .revisionConflict)
            }
            for index in 0..<native.pageCount {
                try safePoint()
                guard let existing = native.page(at: index) else { throw OperationError(code: .invalidPDF) }
                guard !existing.annotations.contains(where: { ($0.value(forAnnotationKey: .name) as? String) == annotationID.uuidString }) else {
                    throw OperationError(code: .revisionConflict)
                }
            }
            let priorCount = page.annotations.count
            guard priorCount < 4096 else { throw OperationError(code: .resourceLimit) }
            let metadata:LDUPdfSDKReviewMetadata?
            if case .typed(let text,let fontName)?=signature?.mark {
                // Requested text/name and the fitted public producer font are
                // operation facts, captured before any raw candidate readback.
                guard let font=annotation.font,font.fontName==fontName else {throw unsupported()}
                guard let author=annotation.userName, let ascii=author.data(using:.ascii),
                      !ascii.isEmpty,ascii.count<=128,ascii.allSatisfy({(32...126).contains($0)}) else {throw unsupported()}
                if let practical=annotation as? ReviewPracticalSignatureAnnotation {
                    metadata=practical.plan.metadata(author:author,formsRotation:typedPlacement?.rotation)
                } else {metadata=LDUPdfSDKReviewMetadata(singleLineText:text,fontName:fontName,fontSize:Double(font.pointSize),producerAuthor:author)}
            } else {metadata=nil}
            annotation.modificationDate = nil; annotation.shouldDisplay = true; annotation.shouldPrint = true
            guard annotation.setValue(annotationID.uuidString, forAnnotationKey: .name) else { throw unsupported() }
            let expectedInk: ExpectedInkGeometry?
            if let requestedStrokes {
                expectedInk = try expectedInkGeometry(annotation, id: annotationID, requestedStrokes: requestedStrokes)
            } else { expectedInk = nil }
            #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
            if let metadata, case .typed(let requestedText,let requestedFont)? = signature?.mark {
                // Immutable operation/producer facts, BEFORE serialization or
                // candidate readback. Test-host attachment, never an admission.
                let intent = ["status=UNQUALIFIED_OUTPUT intentBeforeSDKSerialization=1",
                    "operationID=\(operation.operationID) sessionID=\(operation.sessionID.rawValue)",
                    "revisionID=\(operation.expectedRevisionID.rawValue) sourceSHA256=\(source.revision.contentHash)",
                    "pageID=\(pageID.rawValue) pageIndex=\(pageIndex) annotationID=\(annotationID)",
                    "requestedUTF16=\(Array(requestedText.utf16)) requestedFont=\(requestedFont) fittedSize=\(metadata.fontSize)",
                    "requestedBounds=\(annotation.bounds) inset=2 alignment=left/top-typographic"]
                XCTContext.runActivity(named:"T042 single-line immutable producer intent") { activity in
                    let a = XCTAttachment(string:intent.joined(separator:"\n"))
                    a.name = "T042-single-line-immutable-intent"; a.lifetime = .keepAlways; activity.add(a)
                }
            }
            #endif
            try safePoint(); page.addAnnotation(annotation)
            guard let candidate = native.dataRepresentation(), !candidate.isEmpty, candidate != bytes else { throw loss() }
            guard candidate.count <= WorkerTransportCodec.maximumStageBytes else { throw OperationError(code: .resourceLimit) }
            #if DEBUG
            captureCandidate?(candidate) // raw actual bytes BEFORE any strict refusal
            #endif
            try safePoint()
            guard let subtype = annotation.type else { throw unsupported() }
            let final = try ReviewStageVerifier.importAdded(candidate, original: bytes, facts: prepared.facts,
                page: pageIndex, index: priorCount, id: annotationID, subtype: subtype, bounds: annotation.bounds, metadata: metadata,
                savedBounds: typedPlacement?.bounds, capture: captureImportedCandidate, safePoint: safePoint)
            try verifySaved(final, pageIndex: pageIndex, index: priorCount, expected: annotation,
                annotationID: annotationID, visibleText: measured == nil ? nil:annotation.contents,
                expectedInk: expectedInk, formsPlacement: typedPlacement, safePoint: safePoint)
            if let measurement=measured,let label=annotation.contents {
                try ReviewStageVerifier.measurementAppearance(final,page:pageIndex,id:annotationID,bounds:annotation.bounds,
                    measurement:measurement,label:label,safePoint:safePoint)
            }
            if let signature {
                switch signature.mark {
                case .drawn:
                    let b=annotation.bounds
                    guard let requestedStrokes else { throw loss() }
                    try ReviewStageVerifier.authoredSRGB(final,page:pageIndex,index:priorCount,
                        color:.init(red:0,green:0,blue:0,alpha:1),safePoint:safePoint)
                    try ReviewStageVerifier.inkAppearance(final,page:pageIndex,index:priorCount,bounds:b,
                        strokes:requestedStrokes,color:.init(red:0,green:0,blue:0,alpha:1),
                        width:1,opacity:1,safePoint:safePoint)
                case .typed(let text,let fontName):
                    guard (annotation is ReviewTypedSignatureAnnotation || annotation is ReviewPracticalSignatureAnnotation),Array(annotation.contents?.utf16 ?? "".utf16)==Array(text.utf16),
                          annotation.font?.fontName==fontName else {throw loss()}
                    // Same final bytes already passed mandatory typed proof in verifySaved.
                }
            }
            if let asset {
                try ReviewStageVerifier.assetAppearance(final,page:pageIndex,id:annotationID,bounds:annotation.bounds,
                    image:decodeImage(asset),safePoint:safePoint)
            }
            try safePoint()
            return ProvisionalEdit(bytes: final, baseRevisionID: operation.expectedRevisionID, affectedPageID: pageID,
                annotationID: annotationID, signature: signature, assetSHA256: assetHash, bundledAssetID: asset?.entry.id,
                sourceSHA256: source.revision.contentHash, measurement: measured)
        }
    }

    private static func admitBounds(_ bounds: PDFRect, page: PageID, context: ReviewValidationContext) throws {
        try ReviewAdmission.rect(bounds)
        guard let geometry = context.pages.first(where: { $0.pageID == page })?.geometry else { throw OperationError(code: .revisionConflict) }
        let visible = rect(geometry.mediaBox).intersection(rect(geometry.cropBox))
        guard !visible.isNull, visible.contains(rect(bounds)) else { throw unsupported() }
    }
    private static func measurementBounds(_ points: [PDFPoint]) -> PDFRect {
        let minX = points.map(\.x).min()!, maxX = points.map(\.x).max()!
        let minY = points.map(\.y).min()!, maxY = points.map(\.y).max()!
        return PDFRect(x: minX - 4, y: minY - 4, width: maxX - minX + 8, height: maxY - minY + 28)
    }
    private static func measurementLabel(_ measurement: ReviewMeasurement) throws -> String {
        // Swift's finite Double spelling round-trips; do not truncate a saved
        // calibration/result to a fixed number of significant digits.
        func decimal(_ value: Double) -> String {
            let text = String(value)
            return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
        }
        return decimal(try measurement.value) + " " + measurement.unitLabel
            + " (" + decimal(measurement.calibration.pointsPerUnit) + " pt/" + measurement.calibration.unit.rawValue + ")"
    }
    static func addPaths(_ strokes: [[PDFPoint]], to annotation: PDFAnnotation) throws {
        try ReviewAdmission.strokes(strokes)
        for stroke in strokes {
            let path = NSBezierPath()
            for (index, point) in stroke.enumerated() {
                let local = NSPoint(x: point.x - annotation.bounds.minX, y: point.y - annotation.bounds.minY)
                if index == 0 { path.move(to: local) } else { path.line(to: local) }
            }
            annotation.add(path)
        }
    }
    private static func typed(_ text: String, fontName: String, bounds: CGRect) throws -> PDFAnnotation {
        if fontName == "Helvetica", !ReviewStageVerifier.legacySingleLine(text:text,bounds:bounds) {
            return try ReviewPracticalSignatureAnnotation(bounds:bounds,text:text)
        }
        // First producer/capture experiment is a CLOSED two-text profile.
        // No arbitrary Unicode, control/newline cleanup or font substitution.
        let units = Array(text.utf16)
        guard units == [65,100,97] || units == [65,100,97,32,101,769],
              fontName == "Helvetica", bounds.width == 200, bounds.height == 70,
              bounds.minX.isFinite, bounds.minY.isFinite, bounds.maxX.isFinite, bounds.maxY.isFinite,
              let base = NSFont(name: fontName, size: 12), base.fontName == fontName else { throw unsupported() }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: base]))
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
        let scale = min((bounds.width - 4) / max(1, width), (bounds.height - 4) / max(1, ascent + descent + leading))
        let size = min(72, 12 * scale)
        guard size.isFinite, size == 66, let font = NSFont(name: fontName, size: size), font.fontName == fontName else { throw unsupported() }
        // Refuse actual glyph fallback rather than claim the requested font.
        let fitted = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
        if Array(text.utf16) == [65,100,97], fontName == "Helvetica", size == 66,
           bounds == CGRect(x:40,y:150,width:200,height:70) {
            ReviewStageVerifier.recordPlainAdaProducer(bounds:bounds,base:base as CTFont,fitted:font as CTFont,
                baseLine:line,fittedLine:fitted)
        }
        #endif
        return try ReviewTypedSignatureAnnotation(bounds: bounds, text: text, font: font)
    }
    #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
    /// Genuine expected-object seam, from separately admitted immutable test
    /// intent and the existing producer. Never reads candidate bytes/getters.
    static func typedExpectedForQualification(text:String,annotationID:UUID,
        bounds:CGRect = CGRect(x:40,y:150,width:200,height:70))throws->PDFAnnotation {
        dispatchPrecondition(condition:.onQueue(NativeExecutionLane.queue))
        _ = try VisualSignatureValue(mark:.typed(text:text,fontName:"Helvetica"))
        let annotation=try typed(text,fontName:"Helvetica",bounds:bounds)
        annotation.modificationDate=nil;annotation.shouldDisplay=true;annotation.shouldPrint=true
        guard annotation.setValue(annotationID.uuidString,forAnnotationKey:.name) else {throw unsupported()}
        return annotation
    }
    #endif
    private static func decodeImage(_ asset: ReviewBundledAsset) throws -> CGImage {
        guard asset.bytes.count == asset.entry.byteCount, ReviewAssetCatalog.hash(asset.bytes) == asset.entry.sha256,
              let source = CGImageSourceCreateWithData(asset.bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) == 1, CGImageSourceGetType(source) as String? == "public.png",
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue == 72,
              (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue == 72,
              ((properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1) == 1,
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
              image.width == 72, image.height == 72, image.bitsPerComponent == 8,
              image.colorSpace?.model == .rgb else { throw unsupported() }
        return image
    }
    /// Value-only snapshot of the genuine NEW, unlabelled Ink producer. Normal
    /// service callers capture it against the request BEFORE serialization.
    /// No candidate getter, path, metadata or AP participates in this value.
    struct ExpectedInkGeometry: Equatable, Sendable {
        let annotationID: UUID
        let bounds: CGRect
        let localStrokes: [[PDFPoint]]
        let strokes: [[PDFPoint]]
        fileprivate init(annotationID: UUID, bounds: CGRect, localStrokes: [[PDFPoint]], strokes: [[PDFPoint]]) {
            self.annotationID = annotationID; self.bounds = bounds
            self.localStrokes = localStrokes; self.strokes = strokes
        }
    }
    static func expectedInkGeometry(_ producer: PDFAnnotation, id: UUID,
                                    requestedStrokes: [[PDFPoint]]? = nil) throws -> ExpectedInkGeometry {
        guard producer.type == "Ink", producer.contents == nil,
              producer.value(forAnnotationKey: .name) as? String == id.uuidString,
              let paths = producer.paths else { throw loss() }
        let box = producer.bounds
        try ReviewAdmission.rect(.init(x: box.origin.x, y: box.origin.y, width: box.width, height: box.height))
        let locals = try paths.map { path -> [PDFPoint] in
            guard let points = pathPoints(path) else { throw loss() }; return points
        }
        let global = locals.map { $0.map { PDFPoint(x: $0.x + box.minX, y: $0.y + box.minY) } }
        try ReviewAdmission.strokes(global)
        // The public path must still represent the actual request, without a
        // rounding or alternate placement policy. Preserve that request value.
        if let requestedStrokes {
            try ReviewAdmission.strokes(requestedStrokes)
            let requestedLocal = requestedStrokes.map { $0.map { PDFPoint(x: $0.x - box.minX, y: $0.y - box.minY) } }
            guard locals == requestedLocal else { throw loss() }
        }
        return ExpectedInkGeometry(annotationID: id, bounds: box, localStrokes: locals,
                                   strokes: requestedStrokes ?? global)
    }
    /// Field-scoped, byte-derived semantic proof. T035's checked decimal-string
    /// comparison does not pass through Double or an SDK numeric getter. PDF
    /// integer/real spellings (40 / 40.0) model the SAME numeric field value;
    /// bool/null/reference and a distinct decimal such as 87.28125000000001
    /// never satisfy it. No general comparator or original profile is changed.
    static func requireStoredExpectedInk(_ bytes: Data, page: Int, index: Int,
                                        expected: ExpectedInkGeometry,
                                        safePoint: @escaping () throws -> Void) throws {
        ReviewStageVerifier.trace(.inkExpectedStoredEntered)
        let syntax = try T035PDFSyntax(bytes, safePoint: safePoint), pages = try syntax.pageReferences()
        guard pages.indices.contains(page) else { throw loss() }
        let items = try syntax.annotations(page: pages[page])
        guard items.indices.contains(index) else { throw loss() }
        let selected = try syntax.dictionary(items[index])
        guard selected[syntax.key("Subtype")] == .name(syntax.key("Ink")),
              selected[syntax.key("NM")] == .string(Data(expected.annotationID.uuidString.utf8)),
              case .array(let rectangle)? = selected[syntax.key("Rect")], rectangle.count == 4,
              case .array(let paths)? = selected[syntax.key("InkList")], paths.count == expected.strokes.count else { throw loss() }
        func numbers(_ actual: [T035PDFValue], _ values: [Double]) throws {
            guard actual.count == values.count else { throw loss() }
            for (i, pair) in zip(actual, values).enumerated() {
                if i % 128 == 0 { try safePoint() }
                guard case .number(let token) = pair.0, pair.1.isFinite,
                      try T035PDFSyntax.sameNumber(token, String(pair.1)) else { throw loss() }
            }
        }
        let b = expected.bounds
        try numbers(rectangle, [b.minX, b.minY, b.maxX, b.maxY].map(Double.init))
        for (actual, points) in zip(paths, expected.strokes) {
            try safePoint()
            guard case .array(let coordinates) = actual else { throw loss() }
            try numbers(coordinates, points.flatMap { [$0.x, $0.y] })
        }
        ReviewStageVerifier.trace(.inkExpectedStoredPassed)
    }
    static func verifySaved(_ bytes: Data, pageIndex: Int, index: Int, expected: PDFAnnotation,
                                    annotationID: UUID, visibleText: String? = nil,
                                    expectedInk: ExpectedInkGeometry? = nil, verifiedCalloutIntent: Bool = false,
                                    formsPlacement: ReviewStageVerifier.FormsSignaturePlacement? = nil,
                                    safePoint: @escaping () throws -> Void) throws {
        try safePoint()
        ReviewStageVerifier.trace(.semanticEntered)
        let ink: ExpectedInkGeometry?
        if expected.type == "Ink", expected.contents == nil {
            let genuine = try expectedInkGeometry(expected, id: annotationID, requestedStrokes: expectedInk?.strokes)
            if let expectedInk { guard genuine == expectedInk else { throw loss() } }
            ink = expectedInk ?? genuine
            try requireStoredExpectedInk(bytes, page: pageIndex, index: index, expected: genuine, safePoint: safePoint)
        } else {
            guard expectedInk == nil else { throw loss() }; ink = nil
        }
        let reopened = try PDFKitStage.authenticated(bytes, credential: nil)
        defer { withExtendedLifetime(reopened) {} }
        guard let page = reopened.page(at: pageIndex), page.annotations.indices.contains(index) else { throw loss() }
        let saved = page.annotations[index]
        guard (expected.type == "Text" || saved.bounds == (formsPlacement?.bounds ?? expected.bounds)), saved.type == expected.type, saved.hasAppearanceStream,
              saved.contents?.utf8.map({ $0 }) == expected.contents?.utf8.map({ $0 }),
              saved.value(forAnnotationKey: .name) as? String == annotationID.uuidString,
              saved.shouldDisplay, saved.shouldPrint, saved.action == nil, saved.value(forAnnotationKey: .widgetFieldType) == nil else { throw loss() }
        #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
        let observedColor = saved.color.usingColorSpace(.sRGB), intendedColor = expected.color.usingColorSpace(.sRGB)
        NSLog("T041-adapter-semantic-operands savedRGBA=%g,%g,%g,%g expectedRGBA=%g,%g,%g,%g borderEqual=%d authorEqual=%d",
              observedColor?.redComponent ?? -1, observedColor?.greenComponent ?? -1, observedColor?.blueComponent ?? -1, observedColor?.alphaComponent ?? -1,
              intendedColor?.redComponent ?? -1, intendedColor?.greenComponent ?? -1, intendedColor?.blueComponent ?? -1, intendedColor?.alphaComponent ?? -1,
              saved.border?.lineWidth == expected.border?.lineWidth ? 1 : 0, saved.userName == expected.userName ? 1 : 0)
        #endif
        // This verifier's production callers supply the just-created selected
        // annotation, before returning a product. The closed unlabelled Ink
        // profile has a separate stored/AP/literal proof: PDFKit reopens its
        // RGB correctly but reports color alpha 1 despite numeric /CA 0.5.
        // Retained Ink never takes this path (its original-style proof is exact).
        // Measurement Ink carries a label and keeps its existing RGBA/visible
        // text contract. Add-Ink and drawn signatures have no Contents.
        if expected.type == "Ink", expected.contents == nil {
            guard let intended = expected.color.usingColorSpace(.sRGB),
                  let observed = saved.color.usingColorSpace(.sRGB),
                  observed.redComponent == intended.redComponent,
                  observed.greenComponent == intended.greenComponent,
                  observed.blueComponent == intended.blueComponent,
                  expected.value(forAnnotationKey:.name) as? String == annotationID.uuidString,
                  let width = expected.border?.lineWidth, let ink else { throw loss() }
            let strokes = ink.strokes
            // Mandatory even for a semantic-only test call; this is not an
            // alpha-ignore flag or an optional receipt supplied by a caller.
            try ReviewStageVerifier.newSelectedInk(bytes,page:pageIndex,index:index,id:annotationID,
                bounds:expected.bounds,strokes:strokes,
                color:.init(red:Double(intended.redComponent),green:Double(intended.greenComponent),
                    blue:Double(intended.blueComponent),alpha:Double(intended.alphaComponent)),width:Double(width),safePoint:safePoint)
        } else {
            guard saved.color.usingColorSpace(.sRGB) == expected.color.usingColorSpace(.sRGB) else { throw loss() }
        }
        guard saved.border?.lineWidth == expected.border?.lineWidth,
              saved.userName == expected.userName else { throw loss() }
        if expected.type == "FreeText" {
            #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
            recordTypedFontOperands(bytes,page:pageIndex,index:index,expected:expected.font,saved:saved.font)
            #endif
            guard saved.font?.fontName == expected.font?.fontName else {
                ReviewStageVerifier.trace((saved.font == nil) != (expected.font == nil) ? .typedFontPresenceFailure:.typedFontNameFailure)
                throw loss()
            }
            guard saved.font?.pointSize == expected.font?.pointSize else {
                ReviewStageVerifier.trace(.typedFontSizeFailure);throw loss()
            }
        }
        if ["Highlight","Underline","Squiggly","StrikeOut"].contains(expected.type ?? "") {
            guard saved.quadrilateralPoints == expected.quadrilateralPoints else { throw loss() }
        }
        if expected.type == "Line" {
            guard saved.startPoint == expected.startPoint, saved.endPoint == expected.endPoint,
                  saved.startLineStyle == expected.startLineStyle, saved.endLineStyle == expected.endLineStyle else { throw loss() }
        }
        if expected.type == "PolyLine" {
            guard saved.startLineStyle == expected.startLineStyle,saved.endLineStyle == expected.endLineStyle else {throw loss()}
        }
        for key in ["CL","Vertices","IT","RD"] {
            let annotationKey = PDFAnnotationKey(rawValue:key)
            let a = saved.value(forAnnotationKey:annotationKey), b = expected.value(forAnnotationKey:annotationKey)
            if a != nil || b != nil {
                // The selected callout import has already proved the stored PDF Name.
                // PDFKit exposes that Name with a slash, unlike its input string.
                if verifiedCalloutIntent, key == "IT", (a as? String) == "/FreeTextCallout",
                   (b as? String) == "FreeTextCallout" { continue }
                guard let a = a as? NSObject, let b = b as? NSObject, a.isEqual(b) else { throw loss() }
            }
        }
        if expected.type == "Ink" {
            guard let a = saved.paths, let b = expected.paths, a.count == b.count else { throw loss() }
            for (left, right) in zip(a, b) {
                // Fixed labels distinguish the observed line-445 failure;
                // no coordinates, document values or exception text escape.
                guard let x = pathPoints(left) else {
                    #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
                    NSLog("T041-B1-expectedObject:savedPathUnsupported")
                    #endif
                    throw loss()
                }
                guard let y = pathPoints(right) else {
                    #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
                    NSLog("T041-B1-expectedObject:producerPathUnsupported")
                    #endif
                    throw loss()
                }
                guard x.count == y.count else {
                    #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
                    NSLog("T041-B1-expectedObject:pathCountMismatch")
                    #endif
                    throw loss()
                }
                #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
                observeInkPathsForQualification(saved: saved, producer: expected, page: pageIndex, index: index)
                #endif
                if x != y {
                    #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
                    NSLog("T041-B1-expectedObject:pathCoordinateMismatch")
                    #endif
                    // Only NEW unlabelled Ink has the stronger exact stored
                    // request/producer proof above. Getter coordinates remain
                    // observational there; measurement Ink keeps equality.
                    guard ink != nil else { throw loss() }
                    ReviewStageVerifier.trace(.inkGetterCoordinatesDiffer)
                }
            }
        }
        // Independent Core Graphics dictionary readback of actual saved /Rect,
        // /Subtype and a real normal AP stream, not an in-memory draw flag.
        ReviewStageVerifier.trace(.semanticGettersPassed)
        guard let provider = CGDataProvider(data: bytes as CFData), let cg = CGPDFDocument(provider),
              let rawPage = cg.page(at: pageIndex + 1)?.dictionary else { throw loss() }
        var annotations: CGPDFArrayRef?, raw: CGPDFDictionaryRef?, ap: CGPDFDictionaryRef?, stream: CGPDFStreamRef?
        var rawRect: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(rawPage, "Annots", &annotations), let annotations,
              CGPDFArrayGetDictionary(annotations, index, &raw), let raw,
              CGPDFDictionaryGetArray(raw, "Rect", &rawRect), let rawRect, CGPDFArrayGetCount(rawRect) == 4,
              CGPDFDictionaryGetDictionary(raw, "AP", &ap), let ap,
              CGPDFDictionaryGetStream(ap, "N", &stream), stream != nil else { throw loss() }
        var flags:CGPDFInteger=0,flagObject:CGPDFObjectRef?
        guard CGPDFDictionaryGetObject(raw,"F",&flagObject),let flagObject,CGPDFObjectGetType(flagObject) == .integer,
              CGPDFDictionaryGetInteger(raw,"F",&flags),flags>=0,flags<=1023,flags & 4 != 0,
              flags & (1|2|32|64|128|512) == 0 else {throw loss()}
        var coordinates = [Double]()
        for i in 0..<4 {
            var number: CGPDFReal = 0
            guard CGPDFArrayGetNumber(rawRect, i, &number), number.isFinite else { throw loss() }
            coordinates.append(Double(number))
        }
        // Text-note SDK getters expand their display icon. The independent
        // stored /Rect check in importAdded uses the requested rectangle.
        if expected.type != "Text" {
            let bounds = formsPlacement?.bounds ?? expected.bounds
            guard coordinates == [bounds.minX, bounds.minY, bounds.maxX, bounds.maxY].map(Double.init) else { throw loss() }
        }
        var subtype: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(raw, "Subtype", &subtype), let subtype, String(cString: subtype) == expected.type else { throw loss() }
        if expected.type == "Ink" {
            var list: CGPDFArrayRef?
            guard CGPDFDictionaryGetArray(raw, "InkList", &list), let list, let paths = expected.paths,
                  CGPDFArrayGetCount(list) == paths.count else { throw loss() }
            for (i, path) in paths.enumerated() {
                guard let points = pathPoints(path) else { throw loss() }
                let values = ink.map { $0.strokes[i].flatMap { [$0.x, $0.y] } }
                    ?? points.flatMap { [$0.x + expected.bounds.minX, $0.y + expected.bounds.minY] }
                var savedPath: CGPDFArrayRef?
                guard CGPDFArrayGetArray(list, i, &savedPath), let savedPath, CGPDFArrayGetCount(savedPath) == values.count else { throw loss() }
                for j in values.indices {
                    var coordinate: CGPDFReal = 0
                    guard CGPDFArrayGetNumber(savedPath, j, &coordinate), coordinate.isFinite else { throw loss() }
                    // For request-bound NEW unlabelled Ink the mandatory
                    // lexical stored proof already compares every exact value.
                    // CG's decimal conversion has the independently observed
                    // one-ULP drift; it remains a type/count/finite corroborator.
                    // Labelled/other Ink retains its original numeric contract.
                    if ink == nil, Double(coordinate) != values[j] { throw loss() }
                }
            }
        }
        // This independently consumes the saved AP rather than asking PDFKit
        // to redraw annotation metadata. Semantic/literal-mask tests supply
        // separate intent controls; nonblank alone is not full fidelity proof.
        ReviewStageVerifier.trace(.semanticStoredPassed);ReviewStageVerifier.trace(.semanticPixelsEntered)
        let actualPixels = try ReviewStageVerifier.savedPixels(bytes, page: pageIndex, id: annotationID, safePoint: safePoint)
        guard actualPixels.contains(where: { $0 < 240 }) else { throw loss() }
        ReviewStageVerifier.trace(.semanticPixelsPassed)
        if let practical=expected as? any ReviewPracticalTextProducer {
            guard let text=expected.contents,let author=expected.userName else {throw loss()}
            try ReviewStageVerifier.practicalSingleLineAppearance(bytes,page:pageIndex,index:index,id:annotationID,
                bounds:formsPlacement?.bounds ?? expected.bounds,text:text,author:author,mode:practical.plan.mode,
                formsPlacement:formsPlacement,safePoint:safePoint)
        } else if expected is ReviewTypedSignatureAnnotation {
            // Mandatory even for a semantic-only call with the genuine private
            // producer. Trusted class selects the full NEW proof; candidate Q
            // loss must never choose the historical CTFrame/generic route.
            ReviewStageVerifier.trace(.typedSingleLineProducerSelected)
            guard let text=expected.contents,let font=expected.font else {throw loss()}
            try ReviewStageVerifier.singleLineAppearance(bytes,page:pageIndex,index:index,id:annotationID,bounds:expected.bounds,
                text:text,fontName:font.fontName,fontSize:Double(font.pointSize),safePoint:safePoint)
        } else if let text=visibleText ?? (expected.type == "FreeText" ? expected.contents:nil) {
            try ReviewStageVerifier.visibleText(bytes,page:pageIndex,index:index,expected:text,safePoint:safePoint)
        }
        ReviewStageVerifier.trace(.semanticPassed)
    }
    private static func pathPoints(_ path: NSBezierPath) -> [PDFPoint]? {
        guard path.elementCount <= 4096 else { return nil }
        var output: [PDFPoint] = []
        for index in 0..<path.elementCount {
            var points = [NSPoint](repeating: .zero, count: 3)
            let element = points.withUnsafeMutableBufferPointer { path.element(at: index, associatedPoints: $0.baseAddress) }
            guard element == (index == 0 ? .moveTo : .lineTo),
                  points[0].x.isFinite, points[0].y.isFinite else { return nil }
            output.append(.init(x: points[0].x, y: points[0].y))
        }
        return output
    }
    #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
    /// Selected style metadata on the existing XCTest attachment lifecycle.
    /// Never records Contents, arbitrary DA programs, font bytes or paths.
    private static func recordTypedFontOperands(_ bytes:Data,page:Int,index:Int,expected:NSFont?,saved:NSFont?) {
        func unavailable()->OperationError {OperationError(code:.verificationFailed)}
        func boundedName(_ value:String)->String {
            guard value.utf8.count<=128,value.utf8.allSatisfy({$0>=32 && $0<=126}) else {return "redacted-name"}
            return value
        }
        func font(_ value:NSFont?)->String {
            guard let value else {return "nil"}
            return "PostScriptName=\(boundedName(value.fontName)) pointSize=\(String(format:"%.17g",Double(value.pointSize))) pointSizeBits=\(Double(value.pointSize).bitPattern)"
        }
        var lines=["gate=typedFontOperands","expected: \(font(expected))","saved: \(font(saved))"]
        do {
            let syntax=try T035PDFSyntax(bytes),pages=try syntax.pageReferences()
            guard pages.indices.contains(page) else {throw unavailable()}
            let items=try syntax.annotations(page:pages[page])
            guard items.indices.contains(index) else {throw unavailable()}
            let selected=try syntax.dictionary(items[index])
            func key(_ text:String)->Data {Data(text.utf8)}
            if let da=selected[key("DA")] {
                let value=try syntax.resolve(da),type:String,data:Data?
                switch value {
                case .name(let d):type="name";data=d
                case .string(let d):type="string";data=d
                case .null:type="null";data=nil
                case .number:type="number";data=nil
                case .boolean:type="boolean";data=nil
                case .array:type="array";data=nil
                case .dictionary:type="dictionary";data=nil
                case .stream:type="stream";data=nil
                case .reference:type="unresolved-reference";data=nil
                }
                lines.append("DA.type=\(type)")
                if let data {
                    // Only the known closed Helvetica/size/Tf/black recipe is
                    // printable. All other DA byte sequences remain private.
                    let raw=data.count<=128 ? (String(data:data,encoding:.ascii) ?? ""):""
                    let parts=raw.replacingOccurrences(of:"#20",with:" ").split(separator:" ")
                    if data.count<=128,parts.count==5,parts[0]=="Helvetica",parts[2]=="Tf",parts[3]=="0",parts[4]=="g",
                       parts[1].utf8.allSatisfy({($0>=48 && $0<=57) || $0==46}),let size=Double(parts[1]),size.isFinite,(4...72).contains(size) {
                        lines.append("DA.knownValue=\(raw)")
                    } else {lines.append("DA.value=other-redacted byteCount=\(min(data.count,129))")}
                }
            } else {lines.append("DA.type=absent")}
            guard let apValue=selected[key("AP")] else {throw unavailable()}
            let ap=try syntax.dictionary(apValue)
            guard let normal=ap[key("N")],case .stream(let dictionary,let encoded)=try syntax.resolve(normal) else {throw unavailable()}
            if let matrix=dictionary[key("Matrix")] {
                let values=try syntax.array(matrix)
                guard values.count==6 else {throw unavailable()}
                var numbers=[String]()
                for value in values {
                    guard case .number(let text)=try syntax.resolve(value),text.utf8.count<=32,let n=Double(text),n.isFinite,abs(n)<=1000000 else {throw unavailable()}
                    numbers.append(text)
                }
                lines.append("AP.Matrix=\(numbers.joined(separator:","))")
            } else {lines.append("AP.Matrix=absent")}
            // Bounded numeric-only lexical samples of this test-owned AP's
            // text/graphics transforms. These samples are diagnostics, not a
            // parser proof or a replacement for the existing strict verifier.
            let decoded=try syntax.decodedStream(encoded,dictionary:dictionary)
            if decoded.count<=65536,let program=String(data:decoded,encoding:.ascii) {
                let number=#"[+-]?(?:[0-9]+\.?[0-9]*|\.[0-9]+)"#
                let pattern="(?:^|\\s)("+Array(repeating:number,count:6).joined(separator:#"\s+"#)+#")\s+(Tm|cm)(?=\s|$)"#
                let regex=try NSRegularExpression(pattern:pattern)
                var samples=0
                for match in regex.matches(in:program,range:NSRange(program.startIndex...,in:program)).prefix(8) {
                    guard let operands=Range(match.range(at:1),in:program),let op=Range(match.range(at:2),in:program) else {continue}
                    let tokens=program[operands].split(whereSeparator:{$0.isWhitespace})
                    guard tokens.count==6,tokens.allSatisfy({$0.utf8.count<=32 && Double($0).map{$0.isFinite && abs($0)<=1000000} == true}) else {continue}
                    lines.append("AP.lexicalTransform.\(program[op])=\(tokens.joined(separator:","))");samples+=1
                }
                lines.append("AP.lexicalTransformSamples=\(samples) maximum=8")
            } else {lines.append("AP.lexicalTransforms=unavailable")}
            guard let resourceValue=dictionary[key("Resources")] else {throw unavailable()}
            let resources=try syntax.dictionary(resourceValue)
            guard let fontValue=resources[key("Font")] else {throw unavailable()}
            let fonts=try syntax.dictionary(fontValue)
            lines.append("AP.fontResourceCount=\(min(fonts.count,9))")
            for name in fonts.keys.sorted(by:{$0.lexicographicallyPrecedes($1)}).prefix(8) {
                let resource=boundedName(String(data:name,encoding:.ascii) ?? "redacted-name")
                guard let fontValue=fonts[name] else {throw unavailable()}
                let dictionary=try syntax.dictionary(fontValue)
                if case .name(let base)?=dictionary[key("BaseFont")] {
                    lines.append("AP.fontResource=\(resource) BaseFont=\(boundedName(String(data:base,encoding:.ascii) ?? "redacted-name"))")
                } else {lines.append("AP.fontResource=\(resource) BaseFont=absent-or-other")}
            }
        } catch {lines.append("rawSelectedStyle=unavailable")}
        XCTContext.runActivity(named:"T042 selected typed font operands") { activity in
            let a=XCTAttachment(data:Data(lines.joined(separator:"\n").utf8),uniformTypeIdentifier:"public.utf8-plain-text")
            a.name="T042-typed-font-operands";a.lifetime = .keepAlways;activity.add(a)
        }
    }
    #endif
    fileprivate static func rect(_ r: PDFRect) -> CGRect { CGRect(x: r.x, y: r.y, width: r.width, height: r.height) }
    private static func unsupported() -> OperationError { OperationError(code: .unsupportedContent) }
    private static func loss(line: UInt = #line) -> OperationError {
        #if DEBUG
        NSLog("T041-saved-semantic-gate:%lu", line)
        #endif
        return OperationError(code: .fidelityRequiresReview)
    }
}

/// Public complete-line painter only. It does not author PDF syntax/resources
/// or qualify its saved AP. The unchanged finite importer may refuse this AP.
nonisolated private final class ReviewTypedSignatureAnnotation: PDFAnnotation {
    private let line: CTLine
    private let baseline: CGPoint

    init(bounds: CGRect, text: String, font: NSFont) throws {
        func refuse() -> OperationError { OperationError(code: .unsupportedContent) }
        let trusted = font as CTFont, inset = bounds.insetBy(dx: 2, dy: 2)
        let requested = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): trusted,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(srgbRed:0,green:0,blue:0,alpha:1)])
        let complete = CTLineCreateWithAttributedString(requested)
        let range = CTLineGetStringRange(complete)
        var a: CGFloat = 0, d: CGFloat = 0, l: CGFloat = 0
        let width = CTLineGetTypographicBounds(complete, &a, &d, &l)
        let ascent = CTFontGetAscent(trusted), descent = CTFontGetDescent(trusted), leading = CTFontGetLeading(trusted)
        guard range.location == 0, range.length == requested.length,
              [width,Double(a),Double(d),Double(l),Double(ascent),Double(descent),Double(leading)].allSatisfy({$0.isFinite && $0 >= 0}),
              width > 0, width <= inset.width, a == ascent, d == descent, l == leading,
              ascent + descent + leading <= inset.height,
              CTFontGetMatrix(trusted) == .identity else { throw refuse() }
        // Requested bounds + trusted font only; no AP-origin calibration.
        let origin = CGPoint(x: inset.minX, y: inset.maxY - ascent - leading)
        guard origin.y - descent >= inset.minY else { throw refuse() }
        var covered = 0, indices = [CFIndex](), outlineCount = 0
        let units = Array(text.utf16)
        for value in CTLineGetGlyphRuns(complete) as NSArray {
            guard CFGetTypeID(value as CFTypeRef) == CTRunGetTypeID() else { throw refuse() }
            let run = value as! CTRun, runRange = CTRunGetStringRange(run)
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let f = attributes[kCTFontAttributeName], CFGetTypeID(f as CFTypeRef) == CTFontGetTypeID() else { throw refuse() }
            let actual = f as! CTFont, count = CTRunGetGlyphCount(run)
            guard CFEqual(actual,trusted), CTFontCopyPostScriptName(actual) as String == "Helvetica",
                  CTFontGetSize(actual) == font.pointSize, CTRunGetTextMatrix(run) == .identity,
                  CTRunGetStatus(run).rawValue == 0, count > 0, count <= requested.length,
                  runRange.location == covered, runRange.length > 0,
                  runRange.length <= requested.length - covered else { throw refuse() }
            var glyphs = [CGGlyph](repeating:0,count:count), positions = [CGPoint](repeating:.zero,count:count)
            var advances = [CGSize](repeating:.zero,count:count), starts = [CFIndex](repeating:0,count:count)
            CTRunGetGlyphs(run,CFRange(location:0,length:count),&glyphs)
            CTRunGetPositions(run,CFRange(location:0,length:count),&positions)
            CTRunGetAdvances(run,CFRange(location:0,length:count),&advances)
            CTRunGetStringIndices(run,CFRange(location:0,length:count),&starts)
            guard starts.first == covered else { throw refuse() }
            for i in 0..<count {
                let p = positions[i], advance = advances[i], start = starts[i]
                guard glyphs[i] != 0, p.x.isFinite, p.y.isFinite,
                      advance.width.isFinite, advance.height == 0, advance.width >= 0,
                      start >= covered, start < covered + runRange.length,
                      i == 0 || start >= starts[i-1], p.x >= 0, p.x + advance.width <= inset.width else { throw refuse() }
                indices.append(start)
                var placement = CGAffineTransform(translationX:origin.x + p.x,y:origin.y + p.y)
                if let path = CTFontCreatePathForGlyph(actual,glyphs[i],&placement), !path.isEmpty {
                    let box = path.boundingBoxOfPath
                    guard [box.minX,box.minY,box.maxX,box.maxY].allSatisfy(\.isFinite), inset.contains(box) else { throw refuse() }
                    outlineCount += 1
                } else {
                    guard units[start] == 32, advance.width > 0 else { throw refuse() }
                }
            }
            covered += runRange.length
        }
        let expected: [CFIndex] = units.count == 3 ? [0,1,2] : [0,1,2,3,4]
        guard covered == requested.length, outlineCount >= 3,
              indices == expected || (units.count == 6 && indices == [0,1,2,3,4,5]) else { throw refuse() }
        line = complete; baseline = origin
        super.init(bounds: bounds, forType: .freeText, withProperties: nil)
        // Public producer author, fixed BEFORE serialization; never taken from raw T.
        userName = NSFullUserName()
        contents = text; self.font = font
        fontColor = NSColor(srgbRed:0,green:0,blue:0,alpha:1); color = .clear; alignment = .left
        let border = PDFBorder(); border.lineWidth = 0; self.border = border
    }
    required init?(coder: NSCoder) { return nil }
    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        let previousMatrix = context.textMatrix, previousPosition = context.textPosition
        context.saveGState()
        defer { context.restoreGState(); context.textMatrix = previousMatrix; context.textPosition = previousPosition }
        context.clip(to: bounds) // containment already proved; clipping is not fit
        context.setAlpha(1); context.setBlendMode(.normal)
        context.setShadow(offset:.zero,blur:0,color:nil); context.setCharacterSpacing(0)
        context.setFillColor(CGColor(srgbRed:0,green:0,blue:0,alpha:1)); context.setTextDrawingMode(.fill)
        context.textMatrix = .identity; context.textPosition = baseline
        CTLineDraw(line, context) // no superclass FreeText painter/double paint
    }
}

/// Local PDFKit custom graphics, using public draw API, not a PDF stream writer.
/// Saved AP persistence is a required native test gate, not inferred from draw().
nonisolated private final class ReviewImageAnnotation: PDFAnnotation {
    private let image: CGImage
    init(bounds: CGRect, image: CGImage) {
        self.image = image; super.init(bounds: bounds, forType: .stamp, withProperties: nil)
    }
    required init?(coder: NSCoder) { return nil }
    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        context.saveGState(); defer { context.restoreGState() }
        context.clip(to: bounds); context.interpolationQuality = .high
        context.draw(image, in: bounds)
    }
}
nonisolated private final class ReviewMeasurementAnnotation: PDFAnnotation {
    private let label: CTLine
    private let labelPoint: CGPoint
    init(bounds: CGRect, points: [PDFPoint], closed: Bool, label text: String) throws {
        let font = CTFontCreateWithName("Helvetica" as CFString, 10, nil)
        label = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(srgbRed:0,green:0,blue:0,alpha:1)]))
        guard CTLineGetTypographicBounds(label, nil, nil, nil) <= bounds.width - 4 else { throw OperationError(code: .unsupportedContent) }
        labelPoint = CGPoint(x: bounds.minX + 2, y: bounds.maxY - 14)
        super.init(bounds: bounds, forType: .ink, withProperties: nil)
        contents = text; color = NSColor(srgbRed:0,green:0,blue:0,alpha:1)
        let border = PDFBorder(); border.lineWidth = 1; self.border = border
        let path = closed ? points + [points[0]] : points
        try ReviewAssetService.addPaths([path], to: self)
    }
    required init?(coder: NSCoder) { return nil }
    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        context.saveGState(); defer { context.restoreGState() }
        context.clip(to: bounds)
        super.draw(with: box, in: context)
        context.textMatrix = .identity; context.textPosition = labelPoint
        CTLineDraw(label, context)
    }
}

/// Public per-glyph practical painter. Layout/font evidence is captured before
/// serialization; final verification rebuilds a fresh request-only plan.
nonisolated protocol ReviewPracticalTextProducer {var plan:ReviewStageVerifier.PracticalTypedPlan {get}}
nonisolated private final class ReviewPracticalSignatureAnnotation: PDFAnnotation,ReviewPracticalTextProducer {
    let plan: ReviewStageVerifier.PracticalTypedPlan
    init(bounds:CGRect,text:String)throws {
        plan=try ReviewStageVerifier.practicalTypedPlan(text:text,bounds:bounds,safePoint:{})
        super.init(bounds:bounds,forType:.freeText,withProperties:nil)
        userName=NSFullUserName();contents=text;self.font=NSFont(name:"Helvetica",size:plan.size)
        fontColor=NSColor(srgbRed:0,green:0,blue:0,alpha:1);color = .clear;alignment = .left
        let b=PDFBorder();b.lineWidth=0;border=b
    }
    required init?(coder:NSCoder){return nil}
    override func draw(with box:PDFDisplayBox,in context:CGContext) {
        let matrix=context.textMatrix,position=context.textPosition
        context.saveGState();defer {context.restoreGState();context.textMatrix=matrix;context.textPosition=position}
        context.clip(to:bounds);context.setAlpha(1);context.setBlendMode(.normal);context.setShadow(offset:.zero,blur:0,color:nil)
        context.setCharacterSpacing(0);context.setFillColor(CGColor(srgbRed:0,green:0,blue:0,alpha:1));context.setTextDrawingMode(.fill)
        for g in plan.glyphs {
            context.saveGState();context.textMatrix = .identity;context.textPosition = .zero
            var glyph=g.glyph,p=g.position
            CTFontDrawGlyphs(plan.font,&glyph,&p,1,context)
            context.restoreGState()
        }
    }
}
