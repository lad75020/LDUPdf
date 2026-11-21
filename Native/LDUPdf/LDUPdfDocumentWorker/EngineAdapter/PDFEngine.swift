import CoreGraphics
import Foundation
import PDFKit
import os

/// Only byte/value results escape. Every call belongs to NativeExecutionLane.
nonisolated enum PDFEngine {
    static func inspect(_ bytes: Data, request: FoundationStageRequest, credential: EphemeralPDFCredential?) throws -> FoundationStageInspection {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        try request.validate()
        guard request.phase != .readerRender else { throw OperationError(code: .unsupportedContent) }
        guard Int64(bytes.count) == request.transport.sources[0].byteCount,
              ReceiverCapabilities.hash(bytes) == request.transport.sources[0].revision.contentHash else {
            throw OperationError(code: .sourceChanged)
        }
        let result = try observed(bytes, source: request.transport.sources[0], credential: credential, expectedPages: request.manifest.pageIDs.count).inspection
        try result.validate(for: request)
        return result
    }

    /// Comparison-only observation of the supplied immutable descriptor bytes.
    /// Calls the SAME native/PDFKit authored-permission intersection as inspect;
    /// no alternate command is manufactured to bypass the legacy authorizer.
    static func inspectComparison(_ bytes: Data, source: WorkerSourceDescriptor, manifest: PageManifest,
                                  credential: EphemeralPDFCredential?, safePoint: () throws -> Void)
        throws -> (inspection: FoundationStageInspection, observation: CompareSource) {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        try safePoint()
        _ = try manifest.validated()
        guard manifest.pageIDs.count <= 1_000 else { throw OperationError(code: .resourceLimit) }
        guard !manifest.pageIDs.isEmpty else { throw OperationError(code: .verificationFailed) }
        guard Int64(bytes.count) == source.byteCount, ReceiverCapabilities.hash(bytes) == source.revision.contentHash,
              source.identity.contentHash == source.revision.contentHash else { throw OperationError(code: .sourceChanged) }
        return try autoreleasepool {
            let document = try PDFKitStage.authenticated(bytes, credential: credential)
            guard document.pageCount > 0 else { throw OperationError(code: .invalidPDF) }
            guard document.pageCount <= 1_000 else { throw OperationError(code: .resourceLimit) }
            guard document.pageCount == manifest.pageIDs.count else { throw OperationError(code: .verificationFailed) }
            try safePoint()
            let result = try observed(bytes, source: source, credential: credential, expectedPages: document.pageCount).inspection
            guard result.source == source, !result.permissions.locked,
                  result.signatureCount >= 0, result.signatureCount <= 64,
                  result.certificationPermissions.count == result.signatureCount,
                  result.certificationPermissions.allSatisfy({ (0...3).contains($0) }),
                  result.securityRevision == -1 || (2...6).contains(result.securityRevision),
                  result.permissions.encrypted == (result.securityRevision != -1),
                  !result.permissions.encrypted || result.permissions.authenticatedRole != .none else {
                throw OperationError(code: .verificationFailed)
            }
            try result.permissions.authorize(.copy)
            guard document.allowsCopying else { throw OperationError(code: .permissionDenied) }
            var pages: [ComparePage] = []
            for index in manifest.pageIDs.indices {
                try safePoint()
                try autoreleasepool {
                    guard let page = document.page(at: index), let ref = page.pageRef else { throw OperationError(code: .invalidPDF) }
                    func rect(_ r: CGRect) -> PDFRect { PDFRect(x: r.minX, y: r.minY, width: r.width, height: r.height) }
                    let geometry = try PageGeometry(mediaBox: rect(ref.getBoxRect(.mediaBox)), cropBox: rect(ref.getBoxRect(.cropBox)),
                        rotationDegrees: Int(ref.rotationAngle)).validated()
                    pages.append(ComparePage(pageID: manifest.pageIDs[index], geometry: geometry))
                }
                try safePoint()
            }
            let observation = CompareSource(binding: OperationSourceBinding(sessionID: source.sessionID, revisionID: source.revision.revisionID),
                identity: source.identity, pages: pages)
            try observation.validate()
            try safePoint()
            return (result, observation)
        }
    }

    /// Actual import metadata from the descriptor bytes, independently cross-checked
    /// by the existing PDFium facts/PDFKit permission inspection on this lane.
    static func describeReader(_ bytes: Data, request: FoundationStageRequest, credential: EphemeralPDFCredential?,
                               safePoint: () throws -> Void) throws -> (FoundationStageInspection, ReaderDocumentDescription) {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        try request.validate()
        guard request.phase == .readerInspect || request.phase == .readerQuery || request.phase == .readerBookmark || request.phase == .readerRender,
              Int64(bytes.count) == request.transport.sources[0].byteCount,
              ReceiverCapabilities.hash(bytes) == request.transport.sources[0].revision.contentHash else {
            throw OperationError(code: .sourceChanged)
        }
        try safePoint()
        let document = try PDFKitStage.authenticated(bytes, credential: credential)
        let count = document.pageCount
        guard count > 0 else { throw OperationError(code: .invalidPDF) }
        guard count <= 1_000 else { throw OperationError(code: .resourceLimit) }
        let manifest: PageManifest
        if request.manifest.pageIDs.isEmpty {
            guard request.phase == .readerInspect else { throw OperationError(code: .revisionConflict) }
            manifest = PageManifest(pageIDs: (0..<count).map { _ in PageID(rawValue: UUID()) })
        } else {
            // The source/revision already binds these bytes. A contradictory
            // declared page count is an inspection failure, not a new revision.
            guard request.manifest.pageIDs.count == count else { throw OperationError(code: .verificationFailed) }
            manifest = request.manifest
        }
        var geometry: [PageGeometry] = []
        for index in 0..<count {
            try safePoint()
            guard let page = document.page(at: index) else { throw OperationError(code: .invalidPDF) }
            func rect(_ box: PDFDisplayBox) -> PDFRect {
                let r = page.bounds(for: box)
                return PDFRect(x: Double(r.minX), y: Double(r.minY), width: Double(r.width), height: Double(r.height))
            }
            geometry.append(try PageGeometry(mediaBox: rect(.mediaBox), cropBox: rect(.cropBox),
                rotationDegrees: page.rotation).validated())
        }
        let inspection = try observed(bytes, source: request.transport.sources[0], credential: credential, expectedPages: count).inspection
        try inspection.validate(for: request)
        let description = ReaderDocumentDescription(manifest: manifest, geometry: geometry)
        try description.validate(for: request, inspection: inspection)
        try safePoint()
        return (inspection, description)
    }

    static func roundTrip(_ bytes: Data, request: FoundationStageRequest, credential: EphemeralPDFCredential?,
                          safePoint: () throws -> Void,
                          nativeEntered: (() -> Void)? = nil, nativeDrained: (() -> Void)? = nil,
                          diagnostic: ((String, String) -> Void)? = nil,
                          transform: ((Data) throws -> Data)? = nil) throws -> (Data, FoundationStageInspection) {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        try request.validate()
        guard request.phase != .readerRender else { throw OperationError(code: .unsupportedContent) }
        guard Int64(bytes.count) == request.transport.sources[0].byteCount,
              ReceiverCapabilities.hash(bytes) == request.transport.sources[0].revision.contentHash else {
            throw OperationError(code: .sourceChanged)
        }
        try safePoint()
        let baseline = try diagnosed(.input, "inspection-error", diagnostic) {
            try observed(bytes, source: request.transport.sources[0], credential: credential, expectedPages: request.manifest.pageIDs.count)
        }
        try baseline.inspection.validate(for: request)
        try PermissionAuthorizer.authorize(.edit, request: request.transport.operation, source: request.transport.sources[0],
            inspection: baseline.inspection.policy, consent: request.consent?.ephemeral)
        // A content regeneration is not one of DocMDP's permitted form/comment changes.
        guard baseline.inspection.certificationPermissions.allSatisfy({ $0 == 0 }) else {
            throw OperationError(code: .permissionDenied)
        }
        try safePoint()
        let platformBefore = try diagnosed(.input, "platform-inventory-error", diagnostic) { try PDFKitStage.inventory(bytes, credential: credential) }
        let structuralBefore = try diagnosed(.input, "structure-inventory-error", diagnostic) {
            try native(credential) { try LDUPdfNativeStage.preservation(bytes, password: $0) }
        }
        let nativeOutput = try diagnosed(.pdfium, "native-rewrite-error", diagnostic) { try native(credential) { password in
            // The bridge reopens exactly the same captured immutable bytes,
            // compares facts, and rechecks authored restrictions on its live doc.
            #if DEBUG
            if let nativeEntered {
                return try LDUPdfNativeStage.rewriteForQualification(bytes, password: password, expectedFacts: baseline.facts,
                    indices: request.regenerationIndices.map { NSNumber(value: $0) }, entered: nativeEntered)
            }
            #endif
            return try LDUPdfNativeStage.rewrite(bytes, password: password, expectedFacts: baseline.facts,
                indices: request.regenerationIndices.map { NSNumber(value: $0) })
        } }
        #if DEBUG
        nativeDrained?() // Bridge returned only after its existing lifetime-balance checks.
        #endif
        try safePoint()
        try compareTransition(nativeOutput, transition: .pdfium, source: request.transport.sources[0], credential: credential,
            baseline: baseline.inspection, structure: structuralBefore, platform: platformBefore, diagnostic: diagnostic)
        var final = try diagnosed(.pdfkit, "platform-rewrite-error", diagnostic) { try PDFKitStage.roundTrip(nativeOutput, credential: credential) }
        #if DEBUG
        if let transform { final = try transform(final) }
        #endif
        try safePoint()
        guard final.count <= request.transport.stage.byteLimit else { throw OperationError(code: .resourceLimit) }
        try compareTransition(final, transition: .pdfkit, source: request.transport.sources[0], credential: credential,
            baseline: baseline.inspection, structure: structuralBefore, platform: platformBefore, diagnostic: diagnostic)
        try safePoint()
        return (final, baseline.inspection)
    }

    #if DEBUG
    /// T019-generated candidate only, on the SAME native lane. The enclosing
    /// job already authenticated the selected source and owns all real FDs.
    /// No input/permission/receipt schema changes and no comparator weakening.
    static func roundTripGeneratedOCRForQualification(_ bytes: Data, pageCount: Int,
        safePoint: () throws -> Void) throws -> Data {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        try safePoint()
        let facts = try native { try LDUPdfNativeStage.inspect(bytes, password: $0) }
        guard (facts["pageCount"] as? NSNumber)?.intValue == pageCount else { throw OperationError(code: .verificationFailed) }
        let before = try native { try LDUPdfNativeStage.preservation(bytes, password: $0) }
        let platform = try PDFKitStage.inventory(bytes, credential: nil)
        func check(_ data: Data, _ transition: Transition) throws {
            let after = try native { try LDUPdfNativeStage.preservation(data, password: $0) }
            guard try preservationMatches(before, after, transition: transition, diagnostic: nil),
                  try PDFKitStage.inventory(data, credential: nil) == platform else {
                throw OperationError(code: .fidelityRequiresReview)
            }
        }
        let generated = try native { try LDUPdfNativeStage.rewrite(bytes, password: $0, expectedFacts: facts,
            indices: (0..<pageCount).map { NSNumber(value: $0) }) }
        try safePoint(); try check(generated, .pdfium)
        let final = try PDFKitStage.roundTrip(generated, credential: nil)
        try safePoint(); try check(final, .pdfkit)
        return final
    }
    #endif

    /// Reader-only inventory validates the actual CG outline topology, then
    /// represents only those nodes' structural links by bounded ordinals.
    static func readerPreservationInventory(_ bytes: Data) throws -> NSArray {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        let data = try native { _ in try LDUPdfNativeStage.readerPreservation(bytes) }
        guard data.count <= WorkerTransportCodec.maximumStageBytes,
              let rows = try JSONSerialization.jsonObject(with: data) as? NSArray else {
            throw OperationError(code: .verificationFailed)
        }
        return rows
    }

    /// Operation-local outline application, never independent acceptance. The
    /// bridge starts from immutable ORIGINAL bytes and imports no SDK page/font
    /// graph. Both native preorders are values captured by BookmarkService.
    /// Parent adds the matching Process-mutex selector to LDUPdfNativeStage;
    /// no lifecycle, credential, descriptor or publication policy belongs here.
    static func applyGeneratedOutline(source: Data, candidate: Data,
        beforePreorder: [[Any]], afterPreorder: [[Any]], operationKind: String,
        selectedID: UUID, safePoint: () throws -> Void) throws -> Data {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        guard !source.isEmpty, !candidate.isEmpty,
              source.count <= WorkerTransportCodec.maximumStageBytes,
              candidate.count <= WorkerTransportCodec.maximumStageBytes,
              beforePreorder.count <= 1_024, afterPreorder.count <= 1_024 else {
            throw OperationError(code: .resourceLimit)
        }
        try safePoint()
        let output = try native { _ in
            try LDUPdfNativeStage.applyGeneratedOutline(source, candidate: candidate,
                beforePreorder: beforePreorder, afterPreorder: afterPreorder,
                operationKind: operationKind, selectedID: selectedID.uuidString)
        }
        guard !output.isEmpty, output.count <= WorkerTransportCodec.maximumStageBytes else {
            throw OperationError(code: .verificationFailed)
        }
        try safePoint()
        return output
    }

    /// Called ONLY after ReaderBookmarkVerifier proves the exact outline tree
    /// and every arbitrary outline attribute against independent source/candidate
    /// inventories. The legacy compareTransition/preservationMatches are intact.
    static func compareReaderTransition(source: Data, candidate: Data, request: FoundationStageRequest,
        baseline: FoundationStageInspection, structureBefore: Data, structureAfter: Data,
        safePoint: () throws -> Void) throws {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        try safePoint()
        let after = try observed(candidate, source: request.transport.sources[0], credential: nil,
            expectedPages: baseline.pageCount).inspection
        guard after == baseline else {
            Logger(subsystem: "com.lad75020.LDUPdf", category: "T027Qualification").error("inspection-unequal")
            throw OperationError(code: .fidelityRequiresReview)
        }
        guard try preservationMatches(structureBefore, structureAfter, transition: .pdfkit) else {
            Logger(subsystem: "com.lad75020.LDUPdf", category: "T027Qualification").error("catalog-unequal")
            let left = try JSONSerialization.jsonObject(with: structureBefore) as? NSArray
            let right = try JSONSerialization.jsonObject(with: structureAfter) as? NSArray
            func firstDifference(_ a: Any, _ b: Any, _ path: String, _ depth: Int) -> String? {
                guard depth <= 40 else { return path + "-depth" }
                if let a = a as? NSArray, let b = b as? NSArray {
                    if a.isEqual(b) { return nil }
                    if a.count != b.count {
                        Logger(subsystem: "com.lad75020.LDUPdf", category: "T027Qualification").error("array-length-mismatch-\(a.count)-\(b.count)")
                        let known = ["Font", "FontDescriptor", "FontFile2", "Length", "Length1", "Length2", "Length3", "Filter", "DecodeParms", "FirstChar", "Widths", "Encoding", "BaseFont", "ProcSet", "Type", "Subtype", "FontName", "Flags", "FontBBox", "ItalicAngle", "Ascent", "Descent", "CapHeight", "StemV", "MissingWidth", "XHeight", "CharSet", "CIDSet", "Leading", "StemH", "FontWeight", "FontStretch", "FontFamily", "AvgWidth", "MaxWidth"]
                        for key in known {
                            let hasA = a.contains { ($0 as? NSArray)?.firstObject as? String == key }
                            let hasB = b.contains { ($0 as? NSArray)?.firstObject as? String == key }
                            if hasA != hasB {
                                Logger(subsystem: "com.lad75020.LDUPdf", category: "T027Qualification").error("known-resource-key-presence-\(key, privacy: .public)-\(hasA)-\(hasB)")
                                if let row = a.first(where: { ($0 as? NSArray)?.firstObject as? String == key }) as? NSArray,
                                   row.count == 2, let value = row[1] as? NSArray, value.count == 2,
                                   value[0] as? String == "number", let number = value[1] as? NSNumber {
                                    Logger(subsystem: "com.lad75020.LDUPdf", category: "T027Qualification").error("omitted-known-number-is-zero-\(key, privacy: .public)-\(number == NSNumber(value: 0))")
                                }
                            }
                        }
                        return path + "-array-count"
                    }
                    for i in 0..<a.count {
                        if let difference = firstDifference(a[i], b[i], path + "." + String(i), depth + 1) { return difference }
                    }
                    return path + "-array"
                }
                if let a = a as? NSObject, let b = b as? NSObject, a.isEqual(b) { return nil }
                return path + "-primitive"
            }
            if let left, let right, let path = firstDifference(left, right, "root", 0) {
                Logger(subsystem: "com.lad75020.LDUPdf", category: "T027Qualification").error("difference-indices-\(path, privacy: .public)")
            }
            // Only source-defined key names and equality booleans are logged.
            // No document values, unknown keys, titles or paths enter diagnostics.
            for key in ["Info", "Metadata", "Type", "PageMode", "PageLayout", "Names", "AcroForm", "Lang", "Resources", "Annots"] {
                let a = left?.first { ($0 as? NSArray)?.firstObject as? String == key } as? NSArray
                let b = right?.first { ($0 as? NSArray)?.firstObject as? String == key } as? NSArray
                if a != b {
                    Logger(subsystem: "com.lad75020.LDUPdf", category: "T027Qualification").error("known-catalog-key-unequal-\(key, privacy: .public)")
                }
            }
            throw OperationError(code: .fidelityRequiresReview)
        }
        guard try readerPagePayload(source, safePoint: safePoint) == readerPagePayload(candidate, safePoint: safePoint) else {
            Logger(subsystem: "com.lad75020.LDUPdf", category: "T027Qualification").error("page-payload-unequal")
            throw OperationError(code: .fidelityRequiresReview)
        }
        guard try PDFKitStage.inventory(source, credential: nil) == PDFKitStage.inventory(candidate, credential: nil) else {
            Logger(subsystem: "com.lad75020.LDUPdf", category: "T027Qualification").error("native-page-inventory-unequal")
            throw OperationError(code: .fidelityRequiresReview)
        }
    }

    private struct ReaderPagePayload: Equatable {
        let shape: Int // absent / single stream / array; never merge/re-tokenize.
        let streams: [Data]
        let formats: [Int]
        let boxes: [CGRect]
        let rotation: Int32
    }
    private static func readerKeys(_ dictionary: CGPDFDictionaryRef, allowed: Set<String>) throws {
        var keys: [String] = []
        withUnsafeMutablePointer(to: &keys) { pointer in
            CGPDFDictionaryApplyFunction(dictionary, { key, _, context in
                guard let context else { return }
                let values = context.assumingMemoryBound(to: [String].self)
                if values.pointee.count <= 10_000 { values.pointee.append(String(cString: key)) }
            }, pointer)
        }
        guard keys.count <= 10_000, Set(keys).isSubset(of: allowed) else {
            throw OperationError(code: .unsupportedContent)
        }
    }
    /// The legacy inventory deliberately excludes the page tree and Contents.
    /// Reader edits select no page: compare exact decoded streams as well as all
    /// five boxes/rotation. Unknown page/tree/Contents-stream properties refuse;
    /// they are never silently discarded or certified from raster similarity.
    private static func readerPagePayload(_ bytes: Data, safePoint: () throws -> Void) throws -> [ReaderPagePayload] {
        guard let provider = CGDataProvider(data: bytes as CFData), let document = CGPDFDocument(provider),
              !document.isEncrypted, (1...1_000).contains(document.numberOfPages) else {
            throw OperationError(code: .unsupportedContent)
        }
        let inherited: Set<String> = ["Resources", "MediaBox", "CropBox", "Rotate", "BleedBox", "TrimBox", "ArtBox"]
        var pages: [ReaderPagePayload] = [], total = 0
        for ordinal in 1...document.numberOfPages {
            try safePoint()
            guard let page = document.page(at: ordinal), let dictionary = page.dictionary else {
                throw OperationError(code: .verificationFailed)
            }
            try readerKeys(dictionary, allowed: inherited.union(["Type", "Parent", "Contents", "Annots"]))
            var ancestor: CGPDFDictionaryRef? = dictionary, seen: [CGPDFDictionaryRef] = []
            while let current = ancestor {
                try safePoint()
                guard seen.count <= 32, !seen.contains(where: { $0 == current }) else {
                    throw OperationError(code: .unsupportedContent)
                }
                seen.append(current)
                if current != dictionary { try readerKeys(current, allowed: inherited.union(["Type", "Parent", "Kids", "Count"])) }
                var parent: CGPDFObjectRef?
                if CGPDFDictionaryGetObject(current, "Parent", &parent) {
                    var value: CGPDFDictionaryRef?
                    guard CGPDFDictionaryGetDictionary(current, "Parent", &value), let value else {
                        throw OperationError(code: .unsupportedContent)
                    }
                    ancestor = value
                } else { ancestor = nil }
            }
            var streams: [Data] = [], formats: [Int] = [], shape = 0
            func append(_ stream: CGPDFStreamRef) throws {
                try safePoint()
                guard streams.count < 10_000, let dictionary = CGPDFStreamGetDictionary(stream) else {
                    throw OperationError(code: .resourceLimit)
                }
                try readerKeys(dictionary, allowed: ["Length", "Filter", "DecodeParms"])
                var format = CGPDFDataFormat.raw
                guard let decoded = CGPDFStreamCopyData(stream, &format), format == .raw else {
                    throw OperationError(code: .unsupportedContent)
                }
                let data = decoded as Data
                guard Int64(data.count) <= WorkerTransportCodec.maximumStageBytes - Int64(total) else { throw OperationError(code: .resourceLimit) }
                total += data.count; streams.append(data); formats.append(Int(format.rawValue))
            }
            var contents: CGPDFObjectRef?
            if CGPDFDictionaryGetObject(dictionary, "Contents", &contents), let contents {
                if CGPDFObjectGetType(contents) == .stream {
                    var stream: CGPDFStreamRef?
                    guard CGPDFObjectGetValue(contents, .stream, &stream), let stream else { throw OperationError(code: .unsupportedContent) }
                    shape = 1; try append(stream)
                } else {
                    var array: CGPDFArrayRef?
                    guard CGPDFObjectGetValue(contents, .array, &array), let array, CGPDFArrayGetCount(array) <= 10_000 else {
                        throw OperationError(code: .unsupportedContent)
                    }
                    shape = 2
                    for index in 0..<CGPDFArrayGetCount(array) {
                        var stream: CGPDFStreamRef?
                        guard CGPDFArrayGetStream(array, index, &stream), let stream else { throw OperationError(code: .unsupportedContent) }
                        try append(stream)
                    }
                }
            }
            let boxes = [CGPDFBox.mediaBox, .cropBox, .bleedBox, .trimBox, .artBox].map { page.getBoxRect($0) }
            guard boxes.allSatisfy({ $0.origin.x.isFinite && $0.origin.y.isFinite && $0.width.isFinite && $0.height.isFinite }) else {
                throw OperationError(code: .unsupportedContent)
            }
            pages.append(ReaderPagePayload(shape: shape, streams: streams, formats: formats, boxes: boxes, rotation: page.rotationAngle))
        }
        return pages
    }

    private enum Transition: String { case input, pdfium, pdfkit }

    private static func diagnosed<T>(_ transition: Transition, _ category: StaticString,
                                     _ diagnostic: ((String, String) -> Void)?, _ body: () throws -> T) throws -> T {
        do { return try body() }
        catch { diagnose(transition, category, diagnostic); throw error }
    }

    private static func compareTransition(_ bytes: Data, transition: Transition, source: WorkerSourceDescriptor, credential: EphemeralPDFCredential?,
                                          baseline: FoundationStageInspection, structure: Data, platform: PDFKitStage.Inventory, diagnostic: ((String, String) -> Void)? = nil) throws {
        let after = try diagnosed(transition, "inspection-error", diagnostic) {
            try observed(bytes, source: source, credential: credential, expectedPages: baseline.pageCount).inspection
        }
        guard after == baseline else {
            diagnose(transition, "inspection", diagnostic)
            throw OperationError(code: .fidelityRequiresReview)
        }
        let structureAfter = try diagnosed(transition, "structure-inventory-error", diagnostic) {
            try native(credential) { try LDUPdfNativeStage.preservation(bytes, password: $0) }
        }
        guard try preservationMatches(structure, structureAfter, transition: transition, diagnostic: diagnostic) else {
            throw OperationError(code: .fidelityRequiresReview)
        }
        let platformAfter = try diagnosed(transition, "platform-inventory-error", diagnostic) { try PDFKitStage.inventory(bytes, credential: credential) }
        guard platformAfter == platform else {
            diagnosePlatform(platform, platformAfter, transition: transition, diagnostic: diagnostic)
            throw OperationError(code: .fidelityRequiresReview)
        }
        // Independently ensure encrypted output still rejects unauthenticated open
        // when the original required an opening credential. Never guess two passwords.
        if baseline.permissions.encrypted {
            let fresh = PDFDocument(data: bytes)
            guard fresh?.isEncrypted == true else { throw OperationError(code: .verificationFailed) }
        }
    }

    private static func preservationMatches(_ before: Data, _ after: Data, transition: Transition,
        diagnostic: ((String, String) -> Void)? = nil, reportDifference: Bool = true) throws -> Bool {
        if before == after { return true }
        // CGInventory tags both PDF integers and reals as "number". JSON is a
        // transport for that inventory, not a canonical numeric spelling (e.g.
        // -0 versus 0). Compare complete decoded values with exact NSNumber
        // equality, without rounding, tolerances, omitted keys or reordered arrays.
        // PDF strings and decoded stream bytes remain base64 strings and exact.
        guard before.count <= WorkerTransportCodec.maximumStageBytes,
              after.count <= WorkerTransportCodec.maximumStageBytes,
              let left = try JSONSerialization.jsonObject(with: before) as? NSArray,
              let right = try JSONSerialization.jsonObject(with: after) as? NSArray else {
            diagnose(transition, "structure-invalid", diagnostic)
            throw OperationError(code: .verificationFailed)
        }
        if left.isEqual(right) {
            diagnose(transition, "structure-representation-only", diagnostic)
            return true
        }
        if reportDifference { diagnoseStructure(left, right, transition: transition, diagnostic: diagnostic) }
        return false
    }

    private static func diagnoseStructure(_ left: NSArray, _ right: NSArray, transition: Transition, diagnostic: ((String, String) -> Void)?) {
        #if DEBUG
        guard left.count == right.count else { diagnose(transition, "structure-root-count", diagnostic); return }
        for index in 0..<left.count {
            guard let a = left[index] as? NSArray, let b = right[index] as? NSArray,
                  let key = a.firstObject as? String, let otherKey = b.firstObject as? String, key == otherKey else {
                diagnose(transition, "structure-root-kind", diagnostic); return
            }
            if a.isEqual(b) { continue }
            // Never emit a PDF-supplied key, value, object path or digest.
            switch key {
            case "AcroForm": diagnose(transition, "structure-forms", diagnostic)
            case "Annots":
                let detail = annotationDifference(a, b)
                diagnose(transition, detail.field, diagnostic)
                diagnose(transition, detail.change, diagnostic)
                diagnose(transition, "structure-annotations", diagnostic)
            case "Info": diagnose(transition, "structure-metadata", diagnostic)
            case "Resources": diagnose(transition, "structure-resources", diagnostic)
            default: diagnose(transition, "structure-catalog", diagnostic)
            }
            return
        }
        diagnose(transition, "structure-unknown", diagnostic)
        #endif
    }

    #if DEBUG
    // Observation only: the complete comparator has already refused. Report the
    // first differing annotation/field using constants, never keys or PDF values.
    // Three entries here plus an earlier representation-only entry fit the
    // existing four-entry sideband; no new transport or acceptance path.
    private static func annotationDifference(_ left: NSArray, _ right: NSArray) -> (field: StaticString, change: StaticString) {
        guard left.count == 3, right.count == 3,
              let pageBefore = left[1] as? NSNumber, let pageAfter = right[1] as? NSNumber, pageBefore == pageAfter,
              let a = left[2] as? NSArray, let b = right[2] as? NSArray,
              a.count == 2, b.count == 2, a[0] as? String == "array", b[0] as? String == "array",
              let before = a[1] as? NSArray, let after = b[1] as? NSArray else {
            return ("annotation-array", "difference-shape")
        }
        guard before.count == after.count else { return ("annotation-array", "difference-count") }
        for (x, y) in zip(before, after) {
            guard let x = x as? NSArray, let y = y as? NSArray else { return ("annotation-array", "difference-shape") }
            if x.isEqual(y) { continue }
            guard let a = inventoryDictionary(x), let b = inventoryDictionary(y), let key = differingKey(a, b) else {
                return ("annotation-dictionary", "difference-shape")
            }
            var field: StaticString
            switch key {
            case "AP": field = "annotation-AP"
            case "P": field = "annotation-P"
            case "A": field = "annotation-A"
            case "Dest": field = "annotation-Dest"
            case "T": field = "annotation-T"
            case "V": field = "annotation-V"
            case "Contents": field = "annotation-Contents"
            case "NM": field = "annotation-NM"
            case "M": field = "annotation-M"
            case "Rect": field = "annotation-Rect"
            case "F": field = "annotation-F"
            case "Subtype": field = "annotation-Subtype"
            default: field = "annotation-other-key"
            }
            var from = a[key], to = b[key]
            if key == "AP", let x = from, let y = to,
               let apBefore = inventoryDictionary(x), let apAfter = inventoryDictionary(y),
               let state = differingKey(apBefore, apAfter) {
                switch state {
                case "N": field = "annotation-AP-N"
                case "R": field = "annotation-AP-R"
                case "D": field = "annotation-AP-D"
                default: field = "annotation-AP-other-key"
                }
                from = apBefore[state]; to = apAfter[state]
                if let detail = appearanceDictionaryDifference(from, to) { return detail }
            }
            return (field, inventoryDifference(from, to))
        }
        return ("annotation-array", "difference-shape")
    }

    // CGInventory stores a tagged dictionary at stream[1], not bare entries.
    // Replace the coarse AP label rather than adding an entry to the sideband.
    private static func appearanceDictionaryDifference(_ before: NSArray?, _ after: NSArray?) -> (field: StaticString, change: StaticString)? {
        guard let before, let after, before.count == 4, after.count == 4,
              before[0] as? String == "stream", after[0] as? String == "stream",
              let x = before[1] as? NSArray, let y = after[1] as? NSArray,
              let a = inventoryDictionary(x), let b = inventoryDictionary(y),
              let key = differingKey(a, b) else { return nil }
        let field: StaticString
        switch key {
        case "BBox": field = "appearance-BBox"
        case "Matrix": field = "appearance-Matrix"
        case "Resources": field = "appearance-Resources"
        case "Type": field = "appearance-Type"
        case "Subtype": field = "appearance-Subtype"
        case "FormType": field = "appearance-FormType"
        // The current bridge omits these three encoding keys. These fixed
        // labels are defensive; this inventory cannot observe their changes.
        case "Filter": field = "appearance-Filter"
        case "DecodeParms": field = "appearance-DecodeParms"
        case "Length": field = "appearance-Length"
        default: field = "appearance-unknown-key"
        }
        guard let from = a[key] else { return (field, "difference-added") }
        guard let to = b[key] else { return (field, "difference-removed") }
        if key == "Resources" { return appearanceResourcesDifference(from, to) }
        return (field, diagnosticNumbersEqual(from, to) ? "difference-equivalent-numeric" : "difference-value")
    }

    // Only the first differing category/entry/property is inspected. Arbitrary
    // resource names select an entry internally but never become output labels.
    // Missing categories and missing named entries have distinct fixed labels.
    private static func appearanceResourcesDifference(_ before: NSArray, _ after: NSArray) -> (field: StaticString, change: StaticString) {
        guard let a = inventoryDictionary(before), let b = inventoryDictionary(after),
              let key = differingKey(a, b) else { return ("appearance-Resources", inventoryDifference(before, after)) }
        let field: StaticString, entry: StaticString
        switch key {
        case "Font": field = "resource-Font"; entry = "resource-Font-entry"
        case "XObject": field = "resource-XObject"; entry = "resource-XObject-entry"
        case "ExtGState": field = "resource-ExtGState"; entry = "resource-ExtGState-entry"
        case "ColorSpace": field = "resource-ColorSpace"; entry = "resource-ColorSpace-entry"
        case "Pattern": field = "resource-Pattern"; entry = "resource-Pattern-entry"
        case "Shading": field = "resource-Shading"; entry = "resource-Shading-entry"
        case "Properties": field = "resource-Properties"; entry = "resource-Properties-entry"
        case "ProcSet": return ("resource-ProcSet", inventoryDifference(a[key], b[key]))
        default: return ("resource-unknown-key", inventoryDifference(a[key], b[key]))
        }
        guard let from = a[key], let to = b[key] else { return (field, inventoryDifference(a[key], b[key])) }
        guard let x = inventoryDictionary(from), let y = inventoryDictionary(to),
              let name = differingKey(x, y) else { return (field, inventoryDifference(from, to)) }
        guard let original = x[name], let rewritten = y[name] else { return (entry, inventoryDifference(x[name], y[name])) }
        if key == "Font" { return fontResourceDifference(original, rewritten) }
        return (entry, inventoryDifference(original, rewritten))
    }

    private static func fontResourceDifference(_ before: NSArray, _ after: NSArray) -> (field: StaticString, change: StaticString) {
        guard let a = inventoryDictionary(before), let b = inventoryDictionary(after),
              let key = differingKey(a, b) else { return ("resource-Font-entry", inventoryDifference(before, after)) }
        let field: StaticString
        switch key {
        case "Type": field = "resource-Font-Type"
        case "Subtype": field = "resource-Font-Subtype"
        case "BaseFont": field = "resource-Font-BaseFont"
        case "Name": field = "resource-Font-Name"
        case "Encoding": field = "resource-Font-Encoding"
        case "FirstChar": field = "resource-Font-FirstChar"
        case "LastChar": field = "resource-Font-LastChar"
        case "Widths": field = "resource-Font-Widths"
        case "FontDescriptor": field = "resource-Font-FontDescriptor"
        case "DescendantFonts": field = "resource-Font-DescendantFonts"
        case "ToUnicode": field = "resource-Font-ToUnicode"
        case "CIDSystemInfo": field = "resource-Font-CIDSystemInfo"
        case "CIDToGIDMap": field = "resource-Font-CIDToGIDMap"
        case "DW": field = "resource-Font-DW"
        case "W": field = "resource-Font-W"
        case "DW2": field = "resource-Font-DW2"
        case "W2": field = "resource-Font-W2"
        case "FontMatrix": field = "resource-Font-FontMatrix"
        case "FontBBox": field = "resource-Font-FontBBox"
        case "CharProcs": field = "resource-Font-CharProcs"
        case "Resources": field = "resource-Font-Resources"
        default: field = "resource-Font-unknown-key"
        }
        guard let from = a[key], let to = b[key] else { return (field, inventoryDifference(a[key], b[key])) }
        // One additional fixed dictionary level only; no unbounded font/resource
        // recursion. Other nested values keep the property's label and kind.
        if key == "Encoding" || key == "FontDescriptor",
           let x = inventoryDictionary(from), let y = inventoryDictionary(to),
           let property = differingKey(x, y) {
            if key == "FontDescriptor", property == "FontFile2",
               let detail = fontFile2Difference(x[property], y[property]) { return detail }
            return (fontSubdictionaryField(property, descriptor: key == "FontDescriptor"), inventoryDifference(x[property], y[property]))
        }
        return (field, inventoryDifference(from, to))
    }

    // Observation only, after the complete inventory comparison has refused.
    // Keep two summary slots; the native bridge also logs fixed container facts.
    // Embedded bytes are never omitted from preservationMatches or rewritten.
    private static func fontFile2Difference(_ before: NSArray?, _ after: NSArray?) -> (field: StaticString, change: StaticString)? {
        guard let before, let after, before.count == 4, after.count == 4,
              before[0] as? String == "stream", after[0] as? String == "stream",
              let dictionaryA = before[1] as? NSArray, let dictionaryB = after[1] as? NSArray, dictionaryA.isEqual(dictionaryB),
              let formatA = before[2] as? NSNumber, let formatB = after[2] as? NSNumber,
              formatA.intValue == 0, formatB.intValue == 0 else { return nil } // CGPDFDataFormatRaw.
        let unavailable: (field: StaticString, change: StaticString) = ("fontfile2-directory-unavailable", "fontfile2-unclassified")
        guard let encodedA = before[3] as? String, let encodedB = after[3] as? String,
              encodedA.utf8.count <= 5_592_408, encodedB.utf8.count <= 5_592_408,
              let original = Data(base64Encoded: encodedA), let rewritten = Data(base64Encoded: encodedB),
              original.count <= 4_194_304, rewritten.count <= 4_194_304 else { return unavailable }
        // The DEBUG bridge documents this finite facts mask. It contains no
        // offsets, lengths, tags, font names or PDF values for serialization.
        let facts = UInt(LDUPdfNativeStage.probeFontFile2(original, after: rewritten))
        let blocker = (facts >> 12) & 15
        let exactBlocker = (facts >> 16) & 15
        guard facts & 1 != 0, blocker <= 10, exactBlocker <= 11, facts >> 21 == 0,
              (facts & 2048 != 0) == (blocker == 0),
              (facts & (1 << 20) != 0) == (exactBlocker == 0) else { return unavailable }
        let field: StaticString
        switch facts & 6 {
        case 6: field = "fontfile2-same-length-same-tags"
        case 2: field = "fontfile2-same-length-different-tags"
        case 4: field = "fontfile2-different-length-same-tags"
        default: field = "fontfile2-different-length-different-tags"
        }
        // Every changed table contributes, including unknown tables. Multiple
        // groups get a fixed summary; the console retains each group's fact.
        let change: StaticString
        switch facts & 992 {
        case 32: change = "fontfile2-data-glyphs"
        case 64: change = "fontfile2-data-cmap"
        case 128: change = "fontfile2-data-metrics"
        case 256: change = "fontfile2-data-program"
        case 512: change = "fontfile2-data-other"
        case 0:
            if facts & 1024 != 0 {
                // Replace the generic detail in its existing slot; never append
                // another diagnostic or derive a category from document data.
                // The original checksum-validity diagnosis remains in the
                // console; this slot answers the separate preservation question.
                switch exactBlocker {
                case 0: change = "fontfile2-exact-preservation-proven"
                case 1: change = "fontfile2-exact-unreadable"
                case 2: change = "fontfile2-exact-header"
                case 3: change = "fontfile2-exact-tags-lengths"
                case 4: change = "fontfile2-exact-checksum-values"
                case 5: change = "fontfile2-exact-head-bytes"
                case 6: change = "fontfile2-exact-table-bytes"
                case 7: change = "fontfile2-exact-padding"
                case 8: change = "fontfile2-exact-gap"
                case 9: change = "fontfile2-exact-tail"
                case 10: change = "fontfile2-exact-alignment"
                case 11: change = "fontfile2-exact-DSIG"
                default: return unavailable
                }
            } else {
                switch facts & 24 {
                case 8: change = "fontfile2-head-checkSumAdjustment-only"
                case 16: change = "fontfile2-head-modified-only"
                case 24: change = "fontfile2-head-checkSumAdjustment-modified-only"
                default: change = "fontfile2-decoded-identical"
                }
            }
        default: change = "fontfile2-data-multiple-groups"
        }
        return (field, change)
    }

    private static func fontSubdictionaryField(_ key: String, descriptor: Bool) -> StaticString {
        if !descriptor {
            switch key {
            case "Type": return "resource-Font-Encoding-Type"
            case "BaseEncoding": return "resource-Font-Encoding-BaseEncoding"
            case "Differences": return "resource-Font-Encoding-Differences"
            default: return "resource-Font-Encoding-unknown-key"
            }
        }
        switch key {
        case "Type": return "resource-Font-FontDescriptor-Type"
        case "FontName": return "resource-Font-FontDescriptor-FontName"
        case "FontFamily": return "resource-Font-FontDescriptor-FontFamily"
        case "FontStretch": return "resource-Font-FontDescriptor-FontStretch"
        case "FontWeight": return "resource-Font-FontDescriptor-FontWeight"
        case "Flags": return "resource-Font-FontDescriptor-Flags"
        case "FontBBox": return "resource-Font-FontDescriptor-FontBBox"
        case "ItalicAngle": return "resource-Font-FontDescriptor-ItalicAngle"
        case "Ascent": return "resource-Font-FontDescriptor-Ascent"
        case "Descent": return "resource-Font-FontDescriptor-Descent"
        case "CapHeight": return "resource-Font-FontDescriptor-CapHeight"
        case "StemV": return "resource-Font-FontDescriptor-StemV"
        case "MissingWidth": return "resource-Font-FontDescriptor-MissingWidth"
        case "FontFile": return "resource-Font-FontDescriptor-FontFile"
        case "FontFile2": return "resource-Font-FontDescriptor-FontFile2"
        case "FontFile3": return "resource-Font-FontDescriptor-FontFile3"
        case "CharSet": return "resource-Font-FontDescriptor-CharSet"
        case "CIDSet": return "resource-Font-FontDescriptor-CIDSet"
        default: return "resource-Font-FontDescriptor-unknown-key"
        }
    }

    // Observation only: exact NSNumber equality for a number or an entire
    // nonempty numeric array (e.g. BBox/Matrix), with no tolerance or coercion.
    // The complete comparator has already refused; this cannot admit a stage.
    private static func diagnosticNumbersEqual(_ before: NSArray, _ after: NSArray, depth: Int = 0) -> Bool {
        guard depth <= 32, before.count == 2, after.count == 2,
              let tag = before[0] as? String, let other = after[0] as? String, tag == other else { return false }
        switch tag {
        case "number":
            guard let a = before[1] as? NSNumber, let b = after[1] as? NSNumber else { return false }
            return a.isEqual(to: b)
        case "array":
            guard let a = before[1] as? NSArray, let b = after[1] as? NSArray,
                  a.count > 0, a.count <= 10_000, a.count == b.count else { return false }
            for (x, y) in zip(a, b) {
                guard let x = x as? NSArray, let y = y as? NSArray,
                      diagnosticNumbersEqual(x, y, depth: depth + 1) else { return false }
            }
            return true
        default: return false
        }
    }

    private static func inventoryDictionary(_ value: NSArray) -> [String: NSArray]? {
        guard value.count == 2, value[0] as? String == "dictionary",
              let entries = value[1] as? NSArray, entries.count <= 10_000 else { return nil }
        var result: [String: NSArray] = [:]
        for entry in entries {
            guard let pair = entry as? NSArray, pair.count == 2, let key = pair[0] as? String,
                  let item = pair[1] as? NSArray, result.updateValue(item, forKey: key) == nil else { return nil }
        }
        return result
    }

    private static func differingKey(_ before: [String: NSArray], _ after: [String: NSArray]) -> String? {
        Set(before.keys).union(after.keys).sorted().first { key in
            guard let a = before[key], let b = after[key] else { return true }
            return !a.isEqual(b)
        }
    }

    private static func inventoryDifference(_ before: NSArray?, _ after: NSArray?, depth: Int = 0) -> StaticString {
        guard let before else { return "difference-added" }
        guard let after else { return "difference-removed" }
        guard depth <= 32, let tag = before.firstObject as? String, let other = after.firstObject as? String else {
            return "difference-shape"
        }
        guard tag == other else { return "difference-type" }
        switch tag {
        case "dictionary":
            guard let a = inventoryDictionary(before), let b = inventoryDictionary(after) else { return "difference-shape" }
            guard Set(a.keys) == Set(b.keys) else { return "difference-dictionary-keys" }
            guard let key = differingKey(a, b) else { return "difference-shape" }
            return inventoryDifference(a[key], b[key], depth: depth + 1)
        case "array":
            guard before.count == 2, after.count == 2, let a = before[1] as? NSArray, let b = after[1] as? NSArray else {
                return "difference-shape"
            }
            guard a.count == b.count else { return "difference-count" }
            for (x, y) in zip(a, b) {
                guard let x = x as? NSArray, let y = y as? NSArray else { return "difference-shape" }
                if !x.isEqual(y) { return inventoryDifference(x, y, depth: depth + 1) }
            }
            return "difference-shape"
        case "stream":
            guard before.count == 4, after.count == 4, let a = before[1] as? NSArray, let b = after[1] as? NSArray,
                  let formatBefore = before[2] as? NSNumber, let formatAfter = after[2] as? NSNumber else {
                return "difference-shape"
            }
            if !a.isEqual(b) { return "difference-stream-dictionary" }
            if formatBefore != formatAfter { return "difference-stream-format" }
            return "difference-stream-bytes"
        case "string":
            guard before.count == 2, after.count == 2, let a = before[1] as? String, let b = after[1] as? String else {
                return "difference-shape"
            }
            if let x = diagnosticText(a), let y = diagnosticText(b), x.unicodeScalars.elementsEqual(y.unicodeScalars) {
                return "difference-string-representation"
            }
            return "difference-string-bytes"
        case "page": return "difference-page-reference"
        case "number": return "difference-number"
        case "boolean": return "difference-boolean"
        case "name": return "difference-name"
        default: return "difference-value"
        }
    }

    // Only unambiguous printable ASCII or BOM-marked UTF-16BE is classified.
    // No PDFDocEncoding guess, Unicode normalization or comparator substitution.
    private static func diagnosticText(_ base64: String) -> String? {
        guard base64.utf8.count <= 65_536, let bytes = Data(base64Encoded: base64) else { return nil }
        if bytes.starts(with: [0xfe, 0xff]) { return String(data: Data(bytes.dropFirst(2)), encoding: .utf16BigEndian) }
        guard bytes.allSatisfy({ (0x20...0x7e).contains($0) }) else { return nil }
        return String(data: bytes, encoding: .ascii)
    }
    #endif

    private static func diagnosePlatform(_ before: PDFKitStage.Inventory, _ after: PDFKitStage.Inventory, transition: Transition, diagnostic: ((String, String) -> Void)?) {
        #if DEBUG
        if before.attributes != after.attributes { diagnose(transition, "platform-metadata", diagnostic); return }
        if before.encrypted != after.encrypted || before.lockedWithoutCredential != after.lockedWithoutCredential ||
            before.role != after.role || before.access != after.access { diagnose(transition, "platform-protection", diagnostic); return }
        guard before.pages.count == after.pages.count else { diagnose(transition, "platform-page-count", diagnostic); return }
        for (a, b) in zip(before.pages, after.pages) {
            if a.media != b.media || a.crop != b.crop || a.rotation != b.rotation { diagnose(transition, "platform-geometry", diagnostic); return }
            if a.text != b.text { diagnose(transition, "platform-text", diagnostic); return }
            if a.pixels != b.pixels { diagnose(transition, "platform-render", diagnostic); return }
        }
        diagnose(transition, "platform-unknown", diagnostic)
        #endif
    }

    private static func diagnose(_ transition: Transition, _ category: StaticString, _ diagnostic: ((String, String) -> Void)? = nil) {
        #if DEBUG
        // Fixed labels only; annotation detail keeps the round-trip cap at four.
        diagnostic?(transition.rawValue, String(describing: category))
        NSLog("LDUPdf foundation fidelity stage=%@ category=%@", transition.rawValue, String(describing: category))
        #endif
    }

    #if DEBUG
    // Native regression data is built in-process; it cannot export an actual
    // font. Compare every pair through preservationMatches, including all loss
    // cases even while the positive repack relation is deliberately RED.
    private static func exerciseFontContainerRegressions(diagnostic: ((String, String) -> Void)?) throws {
        let cases = LDUPdfNativeStage.fontFile2ContainerRegressionCases()
        guard cases.count == 40 else { throw OperationError(code: .verificationFailed) }
        var positives = 0, losses = 0, positiveMatch = true, lossMatch = true
        for item in cases {
            guard item.count == 3, let before = item[0] as? Data, let after = item[1] as? Data,
                  let expected = item[2] as? NSNumber, before.count <= 512, after.count <= 512 else {
                throw OperationError(code: .verificationFailed)
            }
            let left = try fontContainerInventory(before), right = try fontContainerInventory(after)
            let forward = try preservationMatches(left, right, transition: .pdfkit, reportDifference: false)
            let reverse = try preservationMatches(right, left, transition: .pdfkit, reportDifference: false)
            if expected.boolValue { positives += 1; positiveMatch = positiveMatch && forward && reverse }
            else { losses += 1; lossMatch = lossMatch && !forward && !reverse }
        }
        guard positives == 5, losses == 35 else { throw OperationError(code: .verificationFailed) }
        // A future narrow rule must preserve the exact surrounding subtree and
        // refuse repacks outside FontFile2. Reuse the first positive font pair.
        guard let before = cases[0][0] as? Data, let after = cases[0][1] as? Data else {
            throw OperationError(code: .verificationFailed)
        }
        for variant in [FontContainerVariant.metadata, .otherFontProperty, .streamFormat,
            .streamDictionary, .unknownDescriptorField, .appearanceBytes] {
            let shared: FontContainerVariant
            switch variant {
            case .metadata, .otherFontProperty, .streamFormat: shared = variant
            default: shared = .normal
            }
            let left = try fontContainerInventory(before, variant: shared)
            let right = try fontContainerInventory(after, variant: variant)
            let forward = try preservationMatches(left, right, transition: .pdfkit, reportDifference: false)
            let reverse = try preservationMatches(right, left, transition: .pdfkit, reportDifference: false)
            lossMatch = lossMatch && !forward && !reverse
        }
        diagnose(.input, lossMatch ? "fontfile2-container-loss-pass" : "fontfile2-container-loss-fail", diagnostic)
        diagnose(.input, positiveMatch ? "fontfile2-container-equivalence-pass" : "fontfile2-container-equivalence-red", diagnostic)
        guard lossMatch else { throw OperationError(code: .verificationFailed) }
    }

    private enum FontContainerVariant { case normal, metadata, otherFontProperty, streamFormat,
        streamDictionary, unknownDescriptorField, appearanceBytes }

    private static func fontContainerInventory(_ bytes: Data, variant: FontContainerVariant = .normal) throws -> Data {
        func dictionary(_ key: String, _ value: NSArray) -> NSArray { ["dictionary", [[key, value]]] }
        let empty: NSArray = ["dictionary", []]
        let streamDictionary = variant == .streamDictionary ? dictionary("fixed-unknown-key", ["number", 1]) : empty
        let font: NSArray = ["stream", streamDictionary, variant == .streamFormat ? 1 : 0, bytes.base64EncodedString()]
        var entries: [[Any]] = [[variant == .otherFontProperty ? "FontFile3" : "FontFile2", font]]
        if variant == .unknownDescriptorField { entries.append(["fixed-unknown-key", ["number", 1]]) }
        let descriptor = dictionary("FontDescriptor", ["dictionary", entries])
        let resources = dictionary("Font", dictionary("fixed-synthetic-font", descriptor))
        let appearance: NSArray = ["stream", dictionary("Resources", resources), 0,
            variant == .appearanceBytes ? "Y2hhbmdlZA==" : "Zml4ZWQ="]
        let annotation = dictionary("AP", dictionary("N", appearance))
        let root: NSArray = variant == .metadata ? [["Info", annotation]] : [["Annots", 0, ["array", [annotation]]]]
        return try JSONSerialization.data(withJSONObject: root)
    }

    /// Fixed synthetic graphs exercise the very same complete comparator used
    /// above. No caller bytes/keys are accepted and no stage can be produced.
    static func exerciseComparatorForQualification(_ mode: FoundationQualificationMode,
        diagnostic: ((String, String) -> Void)?) throws -> Bool {
        let before: String
        let after: String
        switch mode {
        case .numericEquivalent:
            before = #"[["Info",["dictionary",[["n",["number",-0.0]],["m",["number",1.0]]]]]]"#
            after = #"[["Info",["dictionary",[["n",["number",0]],["m",["number",1e0]]]]]]"#
        case .changedNumber:
            before = #"[["Info",["number",1]]]"#; after = #"[["Info",["number",1.0000000001]]]"#
        case .missingKey:
            before = #"[["Info",["dictionary",[["n",["number",1]]]]]]"#; after = #"[["Info",["dictionary",[]]]]"#
        case .arrayOrder:
            before = #"[["Info",["array",[["number",1],["number",2]]]]]"#; after = #"[["Info",["array",[["number",2],["number",1]]]]]"#
        case .changedString:
            before = #"[["Info",["string","YQ=="]]]"#; after = #"[["Info",["string","Yg=="]]]"#
        case .changedStream:
            // Reuse the existing synthetic comparator mode: no new request,
            // production protocol, PDF fixture or test source is introduced.
            let checked = LDUPdfNativeStage.fontFile2ProbeSyntheticCheck()
            let label: StaticString = checked ? "fontfile2-synthetic-pass" : "fontfile2-synthetic-fail"
            diagnose(.input, label, diagnostic)
            guard checked else { throw OperationError(code: .verificationFailed) }
            try exerciseFontContainerRegressions(diagnostic: diagnostic)
            before = #"[["Info",["stream",["dictionary",[]],0,"YQ=="]]]"#; after = #"[["Info",["stream",["dictionary",[]],0,"Yg=="]]]"#
        case .changedStreamFormat:
            before = #"[["Info",["stream",["dictionary",[]],0,"YQ=="]]]"#; after = #"[["Info",["stream",["dictionary",[]],1,"YQ=="]]]"#
        case .changedType:
            before = #"[["Info",["string","YQ=="]]]"#; after = #"[["Info",["name","YQ=="]]]"#
        case .booleanNumber:
            before = #"[["Info",["boolean",true]]]"#; after = #"[["Info",["number",1]]]"#
        default: throw OperationError(code: .unsupportedContent)
        }
        return try preservationMatches(Data(before.utf8), Data(after.utf8), transition: .pdfkit, diagnostic: diagnostic)
    }
    static func injectLossForQualification(_ bytes: Data, mode: FoundationQualificationMode?, credential: EphemeralPDFCredential?) throws -> Data {
        guard let mode, [.loseMetadata, .loseForm, .loseLink, .reversePages].contains(mode) else { return bytes }
        return try autoreleasepool {
            let document = try PDFKitStage.authenticated(bytes, credential: credential)
            switch mode {
            case .loseMetadata: document.documentAttributes = [:]
            case .loseForm:
                guard let field = document.page(at: 0)?.annotations.first(where: { $0.widgetFieldType == .text }) else { throw OperationError(code: .verificationFailed) }
                field.widgetStringValue = "changed"
            case .loseLink:
                guard let page = document.page(at: 0), let link = page.annotations.first(where: { $0.url != nil }) else { throw OperationError(code: .verificationFailed) }
                page.removeAnnotation(link)
            case .reversePages:
                guard document.pageCount == 2 else { throw OperationError(code: .verificationFailed) }
                document.exchangePage(at: 0, withPageAt: 1)
            default: throw OperationError(code: .unsupportedContent)
            }
            guard let altered = document.dataRepresentation() else { throw OperationError(code: .verificationFailed) }
            return altered
        }
    }
    #endif

    private static func observed(_ bytes: Data, source: WorkerSourceDescriptor, credential: EphemeralPDFCredential?, expectedPages: Int)
        throws -> (inspection: FoundationStageInspection, facts: [String: Any]) {
        try autoreleasepool {
            let facts = try native(credential) { try LDUPdfNativeStage.inspect(bytes, password: $0) }
            guard let count = facts["pageCount"] as? NSNumber, count.intValue == expectedPages,
                  let security = facts["securityRevision"] as? NSNumber,
                  let flags = facts["authoredPermissions"] as? NSNumber,
                  let signatures = facts["signatureCount"] as? NSNumber,
                  let certification = facts["certificationPermissions"] as? [NSNumber] else {
                throw OperationError(code: .verificationFailed)
            }
            // A fresh object for EACH credential attempt; unlock's Bool alone
            // cannot prove owner/user, and failed unlock does not relock an object.
            let document = try PDFKitStage.authenticated(bytes, credential: credential)
            let encrypted = security.intValue != -1
            guard document.isEncrypted == encrypted, document.pageCount == expectedPages else {
                throw OperationError(code: .verificationFailed)
            }
            let role: AuthenticatedRole
            switch document.permissionsStatus {
            case .none: role = .none
            case .user: role = .user
            case .owner: role = .owner
            @unknown default: throw OperationError(code: .verificationFailed)
            }
            func allowed(_ bit: UInt32) -> Bool { !encrypted || flags.uint32Value & (1 << bit) != 0 }
            let annotate = allowed(5) && document.allowsCommenting
            let fill = (security.intValue == 2 ? allowed(5) : allowed(8)) && document.allowsFormFieldEntry
            let permissions = PermissionSnapshot(encrypted: encrypted, locked: document.isLocked, authenticatedRole: role,
                canCopy: allowed(4) && document.allowsCopying,
                canEdit: allowed(3) && document.allowsDocumentChanges, canAnnotate: annotate, canFill: fill,
                canSign: fill, canPrint: allowed(2) && document.allowsPrinting)
            return (FoundationStageInspection(source: source, permissions: permissions, securityRevision: security.intValue,
                authoredPermissions: flags.uint32Value, signatureCount: signatures.intValue,
                certificationPermissions: certification.map(\.uint32Value), pageCount: count.intValue), facts)
        }
    }

    private static func native<T>(_ credential: EphemeralPDFCredential? = nil, _ body: (String?) throws -> T) throws -> T {
        do {
            if let credential { return try credential.withPassword { try body($0) } }
            return try body(nil)
        } catch let error as OperationError { throw error }
        catch {
            let known: [Int: OperationErrorCode] = [1: .invalidPDF, 2: .resourceLimit, 3: .cancelled,
                4: .verificationFailed, 5: .unsupportedContent, 6: .passwordRequired, 7: .authenticationFailed, 8: .permissionDenied]
            throw OperationError(code: known[(error as NSError).code] ?? .verificationFailed)
        }
    }
}
