import CoreGraphics
import CryptoKit
import Foundation

nonisolated struct T033TextProduct: Sendable {
    let bytes: Data?
    let result: T033TextResult
    let inspection: FoundationStageInspection
}

/// Synchronous stateless adapter, called by FoundationStageService INSIDE its
/// existing operation/native reservation. No actor, FD/path, library lifetime,
/// native mutex, output publication or mutable SDK graph is owned here.
nonisolated enum TextEditingService {
    static func execute(_ wire: FoundationStageRequest, bytes: Data, options: T033TextOptions,
                        credential: EphemeralPDFCredential?, safePoint: () throws -> Void) throws -> T033TextProduct {
        try executeCore(wire, bytes: bytes, options: options, credential: credential, safePoint: safePoint,
            nativeEntered: nil, candidateTransform: nil)
    }
    #if DEBUG
    /// Test-only observation/final-byte perturbation at the real production
    /// callsite. The ordinary release entry has neither injection parameter.
    static func executeForQualification(_ wire: FoundationStageRequest, bytes: Data, options: T033TextOptions,
        credential: EphemeralPDFCredential?, safePoint: () throws -> Void, nativeEntered: (() -> Void)?,
        candidateTransform: ((Data) throws -> Data)?, rawConservationLoss: Int = 0) throws -> T033TextProduct {
        try executeCore(wire, bytes: bytes, options: options, credential: credential, safePoint: safePoint,
            nativeEntered: nativeEntered, candidateTransform: candidateTransform, rawConservationLoss: rawConservationLoss)
    }
    #endif
    private static func executeCore(_ wire: FoundationStageRequest, bytes: Data, options: T033TextOptions,
        credential: EphemeralPDFCredential?, safePoint: () throws -> Void, nativeEntered: (() -> Void)?,
        candidateTransform: ((Data) throws -> Data)?, rawConservationLoss: Int = 0) throws -> T033TextProduct {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        try safePoint(); try wire.validate()
        guard ["textInspect", "textPreview", "textEdit"].contains(wire.phase.rawValue), case .content(let command) = wire.transport.operation.command,
              wire.transport.sources.count == 1 else { throw OperationError(code: .unsupportedContent) }
        try command.validate()
        let inspected = try PDFEngine.inspect(bytes, request: wire, credential: credential)
        let source = wire.transport.sources[0], operation = wire.transport.operation
        let isHit: Bool
        if case .hitTest = command { isHit = true } else { isHit = false }
        guard wire.phase.rawValue == (isHit ? "textInspect" : options.previewOnly ? "textPreview" : "textEdit") else { throw OperationError(code: .unsupportedContent) }
        try PermissionAuthorizer.authorize(isHit ? .copy : .edit, request: operation, source: source,
            inspection: inspected.policy, consent: isHit ? nil : wire.consent?.ephemeral)
        // No decrypt/rewrite, DocMDP bypass, signature fallback or changed timer.
        guard !inspected.permissions.encrypted, inspected.signatureCount == 0,
              inspected.certificationPermissions.allSatisfy({ $0 == 0 }) else { throw OperationError(code: .unsupportedContent) }
        let page: PageID
        let oldToken: SelectionToken?
        let hit: [NSNumber]?
        switch command {
        case .hitTest(let id, let point):
            page = id; oldToken = nil; hit = [NSNumber(value: point.x),NSNumber(value: point.y)]
            guard options == T033TextOptions() else { throw OperationError(code: .unsupportedContent) }
        case .addText(let id, _, _, _): page = id; oldToken = nil; hit = nil
        case .changeText(let token, _), .formatText(let token, _), .removeElement(let token):
            page = token.pageID; oldToken = token; hit = nil
        default: throw OperationError(code: .unsupportedContent)
        }
        guard let ordinal = wire.manifest.pageIDs.firstIndex(of: page) else { throw OperationError(code: .revisionConflict) }
        let binding = fingerprint(source.revision.contentHash, operation.sessionID, operation.expectedRevisionID, page)
        let context = SelectionContext(sessionID: operation.sessionID, revisionID: operation.expectedRevisionID,
            pages: wire.manifest.pageIDs.map { PageContentIdentity(pageID: $0,
                contentFingerprint: fingerprint(source.revision.contentHash, operation.sessionID, operation.expectedRevisionID, $0)) })
        if let oldToken { try ContentSelector(token: oldToken).validate(in: context) }
        let facts = try LDUPdfNativeStage.inspect(bytes, password: nil)
        let rows = try native(safePoint) { checkpoint in
            #if DEBUG
            if let nativeEntered {
                return try LDUPdfNativeStage.inspectTextForQualification(bytes, expectedFacts: facts, pageIndex: ordinal,
                    binding: binding, hit: hit, safePoint: checkpoint, entered: nativeEntered)
            }
            #endif
            return try LDUPdfNativeStage.inspectText(bytes, expectedFacts: facts, pageIndex: ordinal,
                binding: binding, hit: hit, safePoint: checkpoint)
        }
        guard let raw = rows["objects"] as? [[String: Any]], raw.count <= 2048 else { throw OperationError(code: .verificationFailed) }
        if isHit {
            guard raw.count <= 1 else { throw OperationError(code: .verificationFailed) }
            let elements = try raw.map { try element($0, context: context, page: page, binding: binding) }
            try safePoint(); return T033TextProduct(bytes: nil, result: try .init(elements: elements), inspection: inspected)
        }
        var selected: [String: Any]?, oldElement: ContentElement?
        if let oldToken {
            let matching = raw.filter { $0["locator"] as? String == oldToken.engineObjectLocator }
            guard matching.count == 1 else { throw OperationError(code: .revisionConflict) }
            let actual = try element(matching[0], context: context, page: page, binding: binding)
            guard actual.token == oldToken else { throw OperationError(code: .revisionConflict) }
            try actual.editability.authorizeEditing(using: inspected.permissions)
            selected = matching[0]; oldElement = actual
        }
        let sourceDocument = try cg(bytes)
        guard let nativePage = sourceDocument.page(at: ordinal+1) else { throw OperationError(code: .invalidPDF) }
        // A selected source stream's private dictionary cannot be discarded by
        // replacing Contents. Check every array member before native mutation.
        _ = try T033ContentObserver.content(nativePage, requireTransportKeys: true)
        let oldShow: T033ContentObserver.TextShow?
        if let selected {
            oldShow = try T033TextVerifier.selectedShow(page: nativePage, matrix: numbers(selected["matrix"], count: 6),
                fontSize: number(selected["size"]), text: string(selected["text"]), safePoint: safePoint)
        } else { oldShow = nil }
        var mutation: [String: Any] = [:]
        if let token = oldToken { mutation["locator"] = token.engineObjectLocator }
        var plan: [String: Any]?, font: T033FontResource?, style: TextStyleValue?, frame: PDFRect?, preview: T033TextPreview?
        if case .removeElement = command {
            guard options == T033TextOptions() else { throw OperationError(code: .unsupportedContent) }
            mutation["mode"] = "remove"
        } else {
            let text: String, origin: PDFPoint
            switch command {
            case .addText(_, let value, let point, let requested):
                text = value; origin = point; style = requested; mutation["mode"] = "add"
            case .changeText(_, let value):
                text = value; origin = try originOf(selected); style = try styleOf(selected); mutation["mode"] = "change"
            case .formatText(_, let requested):
                text = try string(selected?["text"]); origin = try originOf(selected); style = requested; mutation["mode"] = "format"
            default: throw OperationError(code: .unsupportedContent)
            }
            guard let resolvedStyle = style, let layoutFrame = options.frame else { throw OperationError(code: .unsupportedContent) }
            try resolvedStyle.validate(); frame = layoutFrame
            let crop = nativePage.getBoxRect(.cropBox).intersection(nativePage.getBoxRect(.mediaBox))
            guard crop.contains(CGRect(x: layoutFrame.x, y: layoutFrame.y, width: layoutFrame.width, height: layoutFrame.height)),
                  resolvedStyle.color?.alpha == nil || resolvedStyle.color?.alpha == 1 else { throw OperationError(code: .unsupportedContent) }
            if let resource = options.font { font = resource }
            else if let data = selected?["fontData"] as? Data, let oldElement,
                    case .text(let descriptor) = oldElement.payload, descriptor.font.embedding == .embedded {
                font = try T033FontResource(referenceID: descriptor.font.referenceID, bytes: data)
            } else { throw OperationError(code: .fidelityRequiresReview) }
            guard let font else { throw OperationError(code: .fidelityRequiresReview) }
            let styleValue: [String: Any] = ["size":resolvedStyle.fontSize,"alignment":resolvedStyle.alignment?.rawValue ?? "left",
                "color":colorOf(resolvedStyle)]
            let box = [layoutFrame.x,layoutFrame.y,layoutFrame.width,layoutFrame.height].map(NSNumber.init(value:))
            let nativePlan = try native(safePoint) { checkpoint in
                try LDUPdfT033Layout.plan(font: font.bytes, text: text, style: styleValue,
                    frame: box, origin: [NSNumber(value: origin.x),NSNumber(value: origin.y)], safePoint: checkpoint)
            }
            plan = nativePlan
            let actualFont = try string(nativePlan["fontName"])
            let originalFont = selected?["fontName"] as? String
            let fontChanged = selected?["fontData"] as? Data != font.bytes
            // PDFium's base-font API strips a PDF subset prefix. Bind the
            // decision to the independently observed source font dictionary.
            let sourceSubset = try oldShow.map { try T033TextVerifier.sourceFontIsSubset(page: nativePage, show: $0) } ?? false
            let requiresReview = selected == nil || sourceSubset || (selected?["embedded"] as? NSNumber)?.boolValue != true
                || (selected?["subset"] as? NSNumber)?.boolValue == true || fontChanged || originalFont != actualFont
                || resolvedStyle.fontName != actualFont
            var acknowledgementPlan = nativePlan
            for key in ["gidMap", "previewRGBA"] {
                if let data = acknowledgementPlan[key] as? Data { acknowledgementPlan[key] = data.base64EncodedString() }
            }
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            let normalized = try T033TextOptions(font: font, frame: layoutFrame)
            // Acknowledgement binds semantic command/session/revision, not the
            // operation/idempotency IDs assigned to the later apply attempt.
            let semanticDigest = hash(try encoder.encode(command) + encoder.encode(normalized)
                + JSONSerialization.data(withJSONObject: acknowledgementPlan, options: [.sortedKeys]) + Data(binding.utf8))
            preview = try T033TextPreview(digest: semanticDigest, requestedFont: originalFont ?? resolvedStyle.fontName,
                actualFont: actualFont, substitutionRequired: requiresReview,
                glyphCount: integer(nativePlan["glyphCount"]), lineCount: integer(nativePlan["lineCount"]),
                raster: T033TextRaster(width: integer(nativePlan["previewWidth"]), height: integer(nativePlan["previewHeight"]),
                    rgba: nativePlan["previewRGBA"] as? Data ?? Data()))
            if options.previewOnly {
                try safePoint(); return T033TextProduct(bytes: nil, result: try .init(preview: preview), inspection: inspected)
            }
            if requiresReview || options.acceptedPreview != nil {
                guard options.acceptedPreview == semanticDigest else { throw OperationError(code: .fidelityRequiresReview) }
            }
            mutation["font"] = font.bytes; mutation["text"] = text; mutation["style"] = styleValue
            mutation["frame"] = box; mutation["origin"] = [origin.x,origin.y]
        }
        // Perform the real edit on the EXISTING native owner's document. Helper
        // generates while page is live; parent full-saves only after it returns.
        var output = try native(safePoint) { checkpoint in
            #if DEBUG
            if rawConservationLoss != 0 {
                return try LDUPdfNativeStage.editTextRawLossForQualification(bytes, expectedFacts: facts, pageIndex: ordinal,
                    binding: binding, command: mutation, loss: rawConservationLoss, safePoint: checkpoint)
            }
            #endif
            return try LDUPdfNativeStage.editText(bytes, expectedFacts: facts, pageIndex: ordinal,
                binding: binding, command: mutation, safePoint: checkpoint)
        }
        #if DEBUG
        if let candidateTransform { output = try candidateTransform(output) }
        #endif
        guard !output.isEmpty, output.count <= wire.transport.stage.byteLimit else { throw OperationError(code: .resourceLimit) }
        try safePoint()
        try T033TextVerifier.verify(source: bytes, candidate: output, pageIndex: ordinal, selected: oldShow,
            plan: plan, font: font?.bytes, size: style?.fontSize, color: style.map(colorOf), frame: frame,
            requestedText: mutation["text"] as? String, safePoint: safePoint)
        try safePoint()
        return T033TextProduct(bytes: output, result: try .init(), inspection: inspected)
    }

    private static func native<T>(_ safePoint: () throws -> Void, _ body: (() -> Bool) throws -> T) throws -> T {
        var failure: (any Error)?
        do {
            let result = try withoutActuallyEscaping(safePoint) { checkpoint in
                try body { do { try checkpoint(); return true } catch { failure = error; return false } }
            }
            if let failure { throw failure }; return result
        } catch {
            if let failure { throw failure }
            if let typed = error as? OperationError { throw typed }
            let e = error as NSError
            guard e.domain == "LDUPdf.Stage" else { throw OperationError(code: .verificationFailed) }
            let code: OperationErrorCode
            switch e.code {
            case 1: code = .invalidPDF
            case 2: code = .resourceLimit
            case 3: code = .cancelled
            case 5: code = .unsupportedContent
            case 8: code = .permissionDenied
            case 9: code = .fidelityRequiresReview
            case 10: code = .revisionConflict
            default: code = .verificationFailed
            }; throw OperationError(code: code)
        }
    }
    private static func element(_ row: [String: Any], context: SelectionContext, page: PageID, binding: String) throws -> ContentElement {
        let b = try numbers(row["bounds"], count: 4), m = try numbers(row["matrix"], count: 6)
        let pageQuad = quad(b[0],b[1],b[2],b[3])
        let token = SelectionToken(sessionID: context.sessionID, revisionID: context.revisionID, pageID: page,
            engineObjectLocator: try string(row["locator"]), boundingQuads: [pageQuad], contentFingerprint: binding)
        let selector = try ContentSelector(token: token)
        try selector.validate(in: context)
        let embedded = (row["embedded"] as? NSNumber)?.boolValue == true
        let subset = (row["subset"] as? NSNumber)?.boolValue == true
        let fontName = try string(row["fontName"])
        let identity = UUID(uuidString: String(hash(Data((binding+fontName).utf8)).prefix(32)).insertingUUIDHyphens())
        guard let identity else { throw OperationError(code: .verificationFailed) }
        let font = try FontSupportValue(referenceID: identity, embedding: subset ? .subset : embedded ? .embedded : .notEmbedded,
            glyphSupport: .unknown, substitution: .previewRequired)
        let descriptor = try TextContentDescriptor(text: string(row["text"]), style: styleOf(row), font: font)
        let transform = try ContentTransformValue(a: m[0], b: m[1], c: m[2], d: m[3], tx: m[4], ty: m[5])
        let det = m[0]*m[3]-m[1]*m[2]
        func inverse(_ p: PDFPoint) -> PDFPoint { .init(x: (m[3]*(p.x-m[4])-m[2]*(p.y-m[5]))/det,
            y: (-m[1]*(p.x-m[4])+m[0]*(p.y-m[5]))/det) }
        let local = PDFQuad(lowerLeft: inverse(pageQuad.lowerLeft), lowerRight: inverse(pageQuad.lowerRight),
            upperRight: inverse(pageQuad.upperRight), upperLeft: inverse(pageQuad.upperLeft))
        let supported = (row["supported"] as? NSNumber)?.boolValue == true
        #if DEBUG
        let unsupportedReason = row["profileDiagnostics"] as? String ?? "Unsupported text transform, clip, marking or rendering state"
        #else
        let unsupportedReason = "Unsupported text transform, clip, marking or rendering state"
        #endif
        return try ContentElement(selector: selector, kind: .text, bounds: local, transform: transform, payload: .text(descriptor: descriptor),
            editability: ContentEditability(editable: supported, reason: supported ? nil : unsupportedReason, requiredPermissions: [.edit]))
    }
    private static func styleOf(_ row: [String: Any]?) throws -> TextStyleValue {
        let color = try numbers(row?["color"], count: 4)
        return TextStyleValue(fontName: try string(row?["fontName"]), fontSize: try number(row?["size"]),
            color: PDFColorValue(red: color[0], green: color[1], blue: color[2], alpha: color[3]), alignment: .left)
    }
    private static func originOf(_ row: [String: Any]?) throws -> PDFPoint {
        let m = try numbers(row?["matrix"], count: 6); return PDFPoint(x: m[4],y: m[5])
    }
    private static func colorOf(_ style: TextStyleValue) -> [Double] {
        style.color.map { [$0.red,$0.green,$0.blue,$0.alpha] } ?? [0,0,0,1]
    }
    private static func number(_ x: Any?) throws -> Double {
        guard let x = x as? NSNumber, x.doubleValue.isFinite else { throw OperationError(code: .verificationFailed) }; return x.doubleValue
    }
    private static func integer(_ x: Any?) throws -> Int { let n = try number(x); guard n.rounded() == n, n >= 0, n <= 4096 else { throw OperationError(code: .verificationFailed) }; return Int(n) }
    private static func numbers(_ x: Any?, count: Int) throws -> [Double] {
        guard let array = x as? [NSNumber], array.count == count else { throw OperationError(code: .verificationFailed) }; return try array.map { try number($0) }
    }
    private static func string(_ x: Any?) throws -> String {
        guard let text = x as? String, !text.isEmpty, text.utf8.count <= 4096 else { throw OperationError(code: .verificationFailed) }; return text
    }
    private static func quad(_ l: Double,_ b: Double,_ r: Double,_ t: Double) -> PDFQuad {
        .init(lowerLeft: .init(x: l,y: b), lowerRight: .init(x: r,y: b), upperRight: .init(x: r,y: t), upperLeft: .init(x: l,y: t))
    }
    private static func cg(_ bytes: Data) throws -> CGPDFDocument {
        guard let provider = CGDataProvider(data: bytes as CFData), let doc = CGPDFDocument(provider) else { throw OperationError(code: .invalidPDF) }; return doc
    }
    private static func fingerprint(_ hash: String,_ session: SessionID,_ revision: RevisionID,_ page: PageID) -> String {
        self.hash(Data((hash+":"+session.rawValue.uuidString+":"+revision.rawValue.uuidString+":"+page.rawValue.uuidString).utf8))
    }
    private static func hash(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x",$0) }.joined() }
}
private extension String {
    nonisolated func insertingUUIDHyphens() -> String {
        var result = ""; for (i,c) in enumerated() { if [8,12,16,20].contains(i) { result.append("-") }; result.append(c) }; return result
    }
}
