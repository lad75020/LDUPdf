import Foundation
import Testing
@testable import LDUPdf

@Suite("T054 conversion value admission")
nonisolated struct T054ConversionValuesTests {
    @Test func registryHasExactDirectionalSetsWithoutShippingProviders() throws {
        #expect(ConversionRegistry.exports.map(\.rawValue) == ["docx", "xlsx", "pptx", "csv", "rtf", "txt", "png", "jpeg", "tiff", "gif", "xml", "html"])
        #expect(Set(ConversionRegistry.inputs.map(\.rawValue)) == Set(["pdf", "docx", "xlsx", "pptx", "png", "jpeg", "tiff", "gif", "rtf", "txt", "html"]))
        for format in ConversionRegistry.exports {
            let value = ConversionCapability(direction: .export, format: format,
                profile: ConversionRegistry.profile(format), platform: Self.platform,
                runtimeAvailable: false, qualificationState: .unqualified, providerEvidence: nil)
            try value.validate()
            #expect(throws: OperationError(code: .providerUnavailable)) { try value.requireReady() }
        }
    }

    @Test(arguments: ConversionRegistry.exports)
    func allExportsPreserveEnvelopeAndSettings(_ format: ConversionFormat) throws {
        let value = try T053Wire.admit(T053Wire.export(format.rawValue))
        #expect(try JSONDecoder().decode(OperationRequest.self, from: JSONEncoder().encode(value)) == value)
    }

    @Test(arguments: ConversionRegistry.inputs)
    func allInputDirections(_ format: ConversionFormat) throws {
        try T053Wire.admit(T053Wire.create(format: format.rawValue, bytes: Data("selected reference only".utf8)))
    }

    @Test func orderRepeatedOccurrencesAndBlankArePreserved() throws {
        let inputs: [[String: Any]] = [
            ["kind": "blank", "width": 612, "height": 792],
            ["kind": "selectedFile", "resource": try T053Wire.asset(format: "pdf", bytes: Data("ref".utf8)),
             "selection": try T053Wire.selection([T053Wire.p3, T053Wire.p1, T053Wire.p3])]]
        for combination in ["combined", "separate"] {
            let value = try T053Wire.admit(["create": ["inputs": inputs, "combination": combination, "targetFormat": "pdf"]])
            guard case .create(let create) = value.command else { Issue.record("Wrong command"); return }
            #expect(create.inputs[1].selection?.range.pageIDs == [T053Wire.p3, T053Wire.p1, T053Wire.p3])
        }
    }

    @Test func closedDecodingAndSemanticErrorsFollowAdmittedPositive() throws {
        let good = try T053Wire.export("jpeg")
        try T053Wire.admit(good)
        var payload = good["convert"] as! [String: Any]
        for value in [NSNull(), ["dpi": 0], ["dpi": 144, "colorProfile": "sRGB", "quality": 2, "background": "white"],
                           ["dpi": 144, "colorProfile": "sRGB", "quality": 0.5, "background": "white", "ignored": true]] as [Any] {
            payload["options"] = value
            try T053Wire.refuse(["convert": payload], because: "Closed explicit settings")
        }
        var foreign = good["convert"] as! [String: Any]
        foreign["selection"] = ["source": try T053Wire.object(OperationSourceBinding(sessionID: T053Wire.session,
            revisionID: RevisionID(rawValue: T053Wire.uuid(999)))), "range": try T053Wire.object(OrderedPageRange(pageIDs: [T053Wire.p1]))]
        #expect(throws: OperationError(code: .revisionConflict)) {
            try JSONDecoder().decode(OperationRequest.self, from: T053Wire.bytes(["convert": foreign]))
        }
    }

    @Test func fidelityReceiptIsScopedAndCannotGrantFileReplacement() throws {
        try ConversionTests().fidelityConsentIsBoundToSelectionAndLossesNotFileReplacement()
    }

    @Test func OCRRuntimeAndCertificationAreIndependent() throws {
        let request = try Self.ocrRequest()
        guard case .ocr(let config) = request.command else { Issue.record("Wrong command"); return }
        let evidence = OCRLanguageCertification(language: "en-US", recognitionRevision: 3, mode: .searchable,
            platform: Self.platform, providerVersion: Self.version, evidenceID: UUID(), evidenceHash: Self.hash)
        let ready = OCRCapabilities(platform: Self.platform, providerVersion: Self.version, recognitionRevision: 3,
            runtimeSupported: ["en-US", "fr-FR"], unavailable: [], certifications: [evidence])
        try config.validate(capabilities: ready)
        let unqualified = OCRCapabilities(platform: Self.platform, providerVersion: Self.version, recognitionRevision: 3,
            runtimeSupported: ["en-US"], unavailable: [], certifications: [])
        #expect(throws: OperationError(code: .providerUnqualified)) { try config.validate(capabilities: unqualified) }
        let unavailable = OCRCapabilities(platform: Self.platform, providerVersion: Self.version, recognitionRevision: 3,
            runtimeSupported: ["en-US"], unavailable: [.init(language: "en-US", reason: .providerUnavailable)], certifications: [evidence])
        #expect(throws: OperationError(code: .providerUnavailable)) { try config.validate(capabilities: unavailable) }
    }

    @Test func OCRIncompleteAggregateAndLowConfidenceNeverComplete() throws {
        let page = OCRPageResult(operationID: T053Wire.uuid(3), source: T053Wire.binding, pageID: T053Wire.p1,
            mode: .searchable, language: "en-US", sourceScanHash: Self.hash, status: .complete,
            lines: ["Recognized"], quads: [.init(x: 1, y: 2, width: 30, height: 10)], confidence: 0.99,
            reviewFlags: [], textRendering: .invisibleAlignedLayer, failure: nil)
        try page.validate()
        let positive = OCRResult(operationID: page.operationID, source: page.source, selectedPageIDs: [page.pageID],
            status: .complete, pages: [page], failure: nil)
        try positive.validate()
        #expect(try JSONDecoder().decode(OCRResult.self, from: JSONEncoder().encode(positive)) == positive)
        let incomplete = OCRResult(operationID: page.operationID, source: page.source, selectedPageIDs: [page.pageID, T053Wire.p2],
            status: .complete, pages: [page], failure: nil)
        #expect(throws: OperationError(code: .verificationFailed)) { try incomplete.validate() }
        var object = try T053Wire.object(page) as! [String: Any]
        object["confidence"] = 0.1
        object["reviewFlags"] = ["lowConfidence"]
        #expect(throws: OperationError(code: .verificationFailed)) { try JSONDecoder().decode(OCRPageResult.self, from: T053Wire.json(object)) }
        object["status"] = "needsReview"
        let review = try JSONDecoder().decode(OCRPageResult.self, from: T053Wire.json(object))
        #expect(review.status == .needsReview)
        object["status"] = "complete"; object["reviewFlags"] = [] as [String]
        let structurallyComplete = try JSONDecoder().decode(OCRPageResult.self, from: T053Wire.json(object))
        #expect(structurallyComplete.confidence == 0.1)
    }

    @Test func RequestBoundOCRAdmitsUnavailableFailureButNotUncertifiedCompletion() throws {
        let request = try Self.ocrRequest()
        guard case .ocr(let config) = request.command else { Issue.record("Wrong command"); return }
        let manifest = PageManifest(pageIDs: config.selection.range.pageIDs)
        let unavailable = OCRCapabilities(platform: Self.platform, providerVersion: Self.version, recognitionRevision: 3,
            runtimeSupported: ["en-US"], unavailable: [.init(language: "en-US", reason: .providerUnavailable)], certifications: [])
        let failed = OCRResult(operationID: request.operationID, source: config.selection.source, selectedPageIDs: manifest.pageIDs,
            status: .failed, pages: [], failure: .providerUnavailable)
        try failed.validate(for: request, manifest: manifest, capabilities: unavailable)
        let wrong = OCRResult(operationID: UUID(), source: config.selection.source, selectedPageIDs: manifest.pageIDs,
            status: .failed, pages: [], failure: .providerUnavailable)
        #expect(throws: OperationError(code: .revisionConflict)) { try wrong.validate(for: request, manifest: manifest, capabilities: unavailable) }
        let page = OCRPageResult(operationID: request.operationID, source: config.selection.source, pageID: T053Wire.p1,
            mode: .searchable, language: "en-US", sourceScanHash: config.sourceScan.contentHash, status: .complete,
            lines: ["Recognized"], quads: [.init(x: 1, y: 2, width: 30, height: 10)], confidence: 0.99,
            reviewFlags: [], textRendering: .invisibleAlignedLayer, failure: nil)
        let complete = OCRResult(operationID: request.operationID, source: config.selection.source, selectedPageIDs: manifest.pageIDs,
            status: .complete, pages: [page], failure: nil)
        #expect(throws: OperationError(code: .providerUnavailable)) { try complete.validate(for: request, manifest: manifest, capabilities: unavailable) }
    }

    @Test func conversionCompleteNeedsBoundProviderAndHonestTerminalStates() throws {
        let loss = ConversionLossReport(reportID: UUID(), source: T053Wire.binding, pageIDs: [T053Wire.p3, T053Wire.p1], changed: [], removed: [])
        let evidence = ConversionProviderEvidence(evidenceID: UUID(), evidenceHash: Self.hash, providerID: "test-only",
            providerVersion: Self.version, subsetID: "test-only", direction: .export, format: .txt,
            profile: "utf8-reading-order", platform: Self.platform)
        let request = try T053Wire.admit(T053Wire.export("txt"))
        guard case .convert(let settings) = request.command else { Issue.record("Wrong command"); return }
        let complete = ConversionResult(operationID: T053Wire.uuid(3), source: T053Wire.binding, format: .txt, version: 1,
            profile: "utf8-reading-order", providerEvidence: evidence, settings: settings, tableProvenance: [], selectedPageIDs: loss.pageIDs,
            status: .complete, validationStatus: .complete, warnings: [], lossReport: loss,
            artifacts: [.init(artifactID: UUID(), contentHash: Self.hash, byteCount: 1, mediaType: "text/plain")], failure: nil)
        try complete.validate()
        #expect(try JSONDecoder().decode(ConversionResult.self, from: JSONEncoder().encode(complete)) == complete)
        var object = try T053Wire.object(complete) as! [String: Any]
        for state in ["needsReview", "failed", "cancelled"] {
            object["status"] = state
            #expect(throws: OperationError.self) { try JSONDecoder().decode(ConversionResult.self, from: T053Wire.json(object)) }
        }
        object["status"] = "complete"; object.removeValue(forKey: "providerEvidence")
        #expect(throws: OperationError(code: .providerUnqualified)) { try JSONDecoder().decode(ConversionResult.self, from: T053Wire.json(object)) }
        var review = try T053Wire.object(complete) as! [String: Any]
        review["status"] = "needsReview"; review["validationStatus"] = "needsReview"; review["artifacts"] = [] as [String]
        var observedLoss = try T053Wire.object(loss) as! [String: Any]
        observedLoss["removed"] = ["text"]
        review["lossReport"] = observedLoss
        let decodedReview = try JSONDecoder().decode(ConversionResult.self, from: T053Wire.json(review))
        #expect(decodedReview.status == .needsReview && decodedReview.lossReport?.removed == ["text"])
        try decodedReview.validate(for: request, manifest: PageManifest(pageIDs: loss.pageIDs))
    }

    static let hash = String(repeating: "a", count: 64)
    static let platform = CapabilityPlatform(operatingSystem: .macOS, majorVersion: 27, minorVersion: 0, architecture: .arm64, channel: .development)
    static let version = ProviderVersion(major: 1, minor: 0, patch: 0)
    static func ocrRequest() throws -> OperationRequest {
        try T053Wire.admit(["ocr": ["selection": try T053Wire.selection([T053Wire.p1]),
            "sourceScan": try T053Wire.asset(format: "pdf", bytes: Data("scan reference".utf8)),
            "mode": "searchable", "languages": ["en-US"], "recognitionRevision": 3, "recognitionLevel": "accurate", "rasterDPI": 144]])
    }
}
