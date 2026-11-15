import CoreGraphics
import CryptoKit
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// T021 source-prepared behavioral RED. Native compile/execution NOT RUN.
/// Freeze this test source before parent RED; retain identical tests for GREEN.
nonisolated final class RedactionQualificationTests: XCTestCase {
    func testControlSyntheticMultipageSourceHasAllCanariesAndIncrementalHistory() throws {
        let f = T021Fixture.make()
        try lane {
            let cg = try T021Fixture.cg(f.bytes)
            let kit = try XCTUnwrap(PDFDocument(data: f.bytes))
            XCTAssertEqual(cg.numberOfPages, 3); XCTAssertEqual(kit.pageCount, 3)
            for marker in T021Fixture.canaries { XCTAssertNotNil(f.bytes.range(of: Data(marker.utf8)), marker) }
            XCTAssertNotNil(f.bytes.range(of: Data("/Prev ".utf8)))
            XCTAssertTrue(kit.page(at: 0)?.string?.contains("T021_VISIBLE_TEXT") == true)
            XCTAssertTrue(kit.page(at: 0)?.annotations.contains { $0.widgetStringValue == "T021_FORM_VALUE" } == true)
            var names: CGPDFDictionaryRef?
            XCTAssertTrue(CGPDFDictionaryGetDictionary(cg.catalog!, "Names", &names))
            XCTAssertNotNil(names)
        }
    }
    func testControlSourceRasterHasIndependentKnownCornerColors() throws {
        let f = T021Fixture.make()
        try lane {
            let rgb = try T021Fixture.render(f.bytes, index: 0, width: 32, height: 24)
            XCTAssertEqual(T021Fixture.pixel(rgb, width: 32, x: 1, y: 1), [255, 0, 0])
            XCTAssertEqual(T021Fixture.pixel(rgb, width: 32, x: 30, y: 1), [0, 255, 0])
            XCTAssertEqual(T021Fixture.pixel(rgb, width: 32, x: 1, y: 22), [0, 0, 255])
            XCTAssertEqual(T021Fixture.pixel(rgb, width: 32, x: 30, y: 22), [255, 255, 0])
        }
    }
    func testControlCropAndRotationFixturesParseWithDistinctDisplayedDimensions() throws {
        try lane {
            for rotation in [0, 90, 180, 270] {
                let f = T021Fixture.make(specs: [.init(originX: 10, originY: 20, inset: 4, rotation: rotation)])
                let p = try XCTUnwrap(try T021Fixture.cg(f.bytes).page(at: 1))
                XCTAssertEqual(p.getBoxRect(.cropBox), CGRect(x: 14, y: 24, width: 24, height: 16))
                XCTAssertEqual(p.rotationAngle, Int32(rotation))
                let w = rotation % 180 == 0 ? 24 : 16, h = rotation % 180 == 0 ? 16 : 24
                let rgb = try T021Fixture.render(f.bytes, index: 0, width: w, height: h)
                XCTAssertEqual(rgb.count, w * h * 3)
                let topLeft: [UInt8] = rotation == 0 ? [255,0,0] : rotation == 90 ? [0,0,255] : rotation == 180 ? [255,255,0] : [0,255,0]
                XCTAssertEqual(T021Fixture.pixel(rgb, width: w, x: 0, y: 0), topLeft)
            }
        }
    }

    func testControl144DPIRenderFillsTheLiteralPageExtent() throws {
        let f = T021Fixture.make()
        let rgb = try lane { try T021Fixture.render(f.bytes, index: 0, width: 64, height: 48) }
        for (x, y, color) in [(1,1,[255,0,0]), (62,1,[0,255,0]), (1,46,[0,0,255]), (62,46,[255,255,0])] {
            XCTAssertEqual(T021Fixture.pixel(rgb, width: 64, x: x, y: y), color.map { UInt8($0) })
        }
    }

    func testPrepareReturnsCompleteOrderedReviewAndExplicitWholeDocumentLosses() throws {
        let f = T021Fixture.make(), r = try prepare(f)
        XCTAssertEqual(r.request, f.request)
        XCTAssertEqual(r.raster.binding, f.request.binding)
        XCTAssertEqual(r.raster.pages.map(\.pageID), f.request.pageIDs)
        XCTAssertEqual(r.geometry.map(\.pageID), f.request.pageIDs)
        XCTAssertEqual(r.losses, Set(RedactionPrototypeLoss.allCases))
        XCTAssertTrue(r.raster.pages[1].masks.isEmpty)
        XCTAssertEqual(r.raster.pages.map(\.pixelWidth), [32,24,20])
        XCTAssertEqual(r.raster.pages.map(\.pixelHeight), [24,32,20])
    }
    func testApplyCallsIndependentVerifierAndReturnsExactByteEvidence() throws {
        let f = T021Fixture.make(), r = try prepare(f), c = try apply(f, r)
        try assertCandidate(c, f)
        let independent = try lane { try RuntimeOutputVerifier.verify(c.pdf, manifest: r.raster,
            expectedBinding: f.request.binding, safePoint: {}) }
        XCTAssertEqual(c.verification, independent)
        XCTAssertEqual(c.review, r)
    }
    func testEveryPageIsImageOnlyIncludingUnmarkedPagesWithHiddenSourceResources() throws {
        let f = T021Fixture.make(), c = try apply(f, prepare(f))
        try lane {
            let doc = try XCTUnwrap(PDFDocument(data: c.pdf))
            XCTAssertEqual(doc.pageCount, 3)
            for i in 0..<3 {
                let page = try XCTUnwrap(doc.page(at: i))
                XCTAssertTrue((page.string ?? "").isEmpty); XCTAssertTrue(page.annotations.isEmpty)
                XCTAssertEqual(page.rotation, 0)
                XCTAssertEqual(page.bounds(for: .mediaBox), page.bounds(for: .cropBox))
                XCTAssertEqual(page.bounds(for: .mediaBox).origin, .zero)
            }
        }
        XCTAssertEqual(c.verification.objectCount, 11) // Exactly 2 + 3 * 3.
        XCTAssertEqual(c.verification.accountedByteCount, c.pdf.count)
    }
    func testForensicCanariesDoNotSurviveFreshObjectInventoryOrExtraction() throws {
        let f = T021Fixture.make(), c = try apply(f, prepare(f))
        try assertCandidate(c, f)
        try lane {
            let cg = try T021Fixture.cg(c.pdf), kit = try XCTUnwrap(PDFDocument(data: c.pdf))
            for key in ["Names", "Metadata", "AcroForm", "OCProperties", "Outlines", "OpenAction"] {
                var object: CGPDFObjectRef?
                XCTAssertFalse(CGPDFDictionaryGetObject(cg.catalog!, key, &object), key)
            }
            for i in 1...cg.numberOfPages {
                let page = try XCTUnwrap(cg.page(at: i)), dictionary = try XCTUnwrap(page.dictionary)
                for key in ["Annots", "Thumb", "Metadata", "PieceInfo"] {
                    var object: CGPDFObjectRef?
                    XCTAssertFalse(CGPDFDictionaryGetObject(dictionary, key, &object), key)
                }
            }
            XCTAssertTrue((kit.string ?? "").isEmpty); XCTAssertNil(kit.outlineRoot)
        }
        // Supplementary raw search only; the independent parser/render receipt above is mandatory.
        for marker in T021Fixture.canaries { XCTAssertNil(c.pdf.range(of: Data(marker.utf8)), marker) }
        XCTAssertNil(c.pdf.range(of: Data("/Prev ".utf8)))
        XCTAssertNil(c.pdf.range(of: Data("/Info ".utf8)))
    }
    func testDestructiveMaskRemovesVisibleTextVectorAndImagePixelsBeforeAnyEncoding() throws {
        let f = T021Fixture.make(), r = try prepare(f), c = try apply(f, r)
        let pixels = try T021Fixture.decode(r.raster.pages[0].sanitizedPNG)
        XCTAssertEqual(T021Fixture.pixel(pixels.rgb, width: 32, x: 12, y: 12), [0,0,0])
        let original = try lane { try T021Fixture.render(f.bytes, index: 0, width: 32, height: 24) }
        XCTAssertNotEqual(T021Fixture.pixel(original, width: 32, x: 12, y: 12), [0,0,0])
        let output = try lane { try T021Fixture.render(c.pdf, index: 0, width: 32, height: 24) }
        XCTAssertEqual(output, pixels.rgb)
    }
    func testEveryOutsidePixelAndEntireUnmarkedPageMatchIndependentSourceRender() throws {
        let f = T021Fixture.make(), r = try prepare(f), c = try apply(f, r)
        for (i, page) in r.raster.pages.enumerated() {
            let original = try lane { try T021Fixture.render(f.bytes, index: i, width: page.pixelWidth, height: page.pixelHeight) }
            let output = try lane { try T021Fixture.render(c.pdf, index: i, width: page.pixelWidth, height: page.pixelHeight) }
            // Independent literal bounds for this fixture; NEVER use producer masks to decide exclusions.
            for y in 0..<page.pixelHeight { for x in 0..<page.pixelWidth {
                let masked = i == 0 ? (7..<25).contains(x) && (7..<17).contains(y) : i == 2 ? x < 5 && y < 5 : false
                let actual = T021Fixture.pixel(output, width: page.pixelWidth, x: x, y: y)
                if masked { XCTAssertEqual(actual, [0,0,0]) }
                else { XCTAssertEqual(actual, T021Fixture.pixel(original, width: page.pixelWidth, x: x, y: y)) }
            } }
        }
    }
    func testMarginsAreExpandedBeforeClippingAndPreserveImmediateOutsidePixels() throws {
        let f = T021Fixture.make(), r = try prepare(f)
        XCTAssertEqual(r.raster.pages[0].masks, [.init(x: 7, y: 7, width: 18, height: 10, fill: f.request.render.fill)])
        XCTAssertEqual(r.raster.pages[2].masks, [.init(x: 0, y: 0, width: 5, height: 5, fill: f.request.render.fill)])
        let p = try T021Fixture.decode(r.raster.pages[0].sanitizedPNG)
        for point in [(7,7),(24,7),(7,16),(24,16)] {
            XCTAssertEqual(T021Fixture.pixel(p.rgb, width: 32, x: point.0, y: point.1), [0,0,0])
        }
        XCTAssertEqual(T021Fixture.pixel(p.rgb, width: 32, x: 6, y: 7), [255,0,0])
    }
    func testFractionalRegionUsesOutwardPixelCoverageAndMargin() throws {
        var f = T021Fixture.make()
        f.request.regions = [.init(pageID: f.request.pageIDs[0], rect: .init(x: 8.25, y: 8.5, width: 1.5, height: 1.25))]
        let r = try prepare(f)
        XCTAssertEqual(r.raster.pages[0].masks, [.init(x: 7, y: 7, width: 4, height: 4, fill: f.request.render.fill)])
        try assertCandidate(apply(f,r), f)
    }
    func test144DPIMarginUsesPixelsAndConsentNamesActualRasterDimensions() throws {
        var f = T021Fixture.make(); f.request.render.dpi = 144; f.request.render.edgeMarginPixels = 2
        let r = try prepare(f)
        XCTAssertEqual(r.raster.pages[0].pixelWidth, 64); XCTAssertEqual(r.raster.pages[0].pixelHeight, 48)
        XCTAssertEqual(r.raster.pages[0].masks, [.init(x: 14, y: 14, width: 36, height: 20, fill: f.request.render.fill)])
        try assertCandidate(apply(f,r), f)
    }
    func test144DPIEveryPixelMatchesIndependentSourceOutsideLiteralMasks() throws {
        var f = T021Fixture.make()
        f.request.render.dpi = 144
        f.request.render.edgeMarginPixels = 2
        let candidate = try apply(f, prepare(f))
        for (index, size) in [(64,48), (48,64), (40,40)].enumerated() {
            let source = try lane { try T021Fixture.render(f.bytes, index: index, width: size.0, height: size.1) }
            let output = try lane { try T021Fixture.render(candidate.pdf, index: index, width: size.0, height: size.1) }
            for y in 0..<size.1 { for x in 0..<size.0 {
                let masked = index == 0 ? (14..<50).contains(x) && (14..<34).contains(y) : index == 2 ? x < 10 && y < 10 : false
                XCTAssertEqual(T021Fixture.pixel(output, width: size.0, x: x, y: y),
                    masked ? [0,0,0] : T021Fixture.pixel(source, width: size.0, x: x, y: y))
            } }
        }
    }

    func testWholePageMaskAndOverlappingSameFillRegionsAreSupported() throws {
        var f = T021Fixture.make()
        f.request.regions = [.init(pageID: f.request.pageIDs[0], rect: .init(x: 0,y: 0,width: 32,height: 24)),
            .init(pageID: f.request.pageIDs[0], rect: .init(x: 1,y: 1,width: 2,height: 2))]
        let r = try prepare(f), c = try apply(f,r)
        XCTAssertEqual(r.raster.pages[0].masks[0], .init(x: 0,y: 0,width: 32,height: 24,fill: f.request.render.fill))
        XCTAssertTrue(try T021Fixture.decode(r.raster.pages[0].sanitizedPNG).rgb.allSatisfy { $0 == 0 })
        try assertCandidate(c,f)
    }
    func testOpaqueFillAndBackgroundSettingsAreExplicitAndBound() throws {
        var f = T021Fixture.make(); f.request.render.fill = .init(red: 0, green: 255, blue: 255)
        f.request.render.background = .init(red: 255, green: 255, blue: 0)
        let r = try prepare(f), c = try apply(f,r)
        XCTAssertEqual(try T021Fixture.decode(r.raster.pages[0].sanitizedPNG).rgb[(12*32+12)*3+1], 255)
        try assertCandidate(c,f)
    }
    func testCropNonzeroOriginsAndAllQuarterTurnsNormalizeWithoutLooseningVerifier() throws {
        for rotation in [0,90,180,270] {
            var f = T021Fixture.make(specs: [.init(originX: 10,originY: 20,inset: 4,rotation: rotation)])
            f.request.regions = [.init(pageID: f.request.pageIDs[0],rect: .init(x: 1,y: 1,width: 2,height: 2))]
            let r = try prepare(f), c = try apply(f,r)
            XCTAssertEqual(r.geometry[0].mediaBox, .init(x: 10,y: 20,width: 32,height: 24))
            XCTAssertEqual(r.geometry[0].cropBox, .init(x: 14,y: 24,width: 24,height: 16))
            XCTAssertEqual(r.geometry[0].clockwiseRotation, rotation)
            XCTAssertEqual(r.geometry[0].output, .init(widthPoints: rotation % 180 == 0 ? 24 : 16, heightPoints: rotation % 180 == 0 ? 16 : 24))
            XCTAssertEqual(r.raster.pages[0].masks, [.init(x: 0,y: 0,width: 4,height: 4,fill: f.request.render.fill)])
            let page = r.raster.pages[0]
            let expected = try lane { try T021Fixture.render(f.bytes,index: 0,width: page.pixelWidth,height: page.pixelHeight) }
            let actual = try lane { try T021Fixture.render(c.pdf,index: 0,width: page.pixelWidth,height: page.pixelHeight) }
            for y in 0..<page.pixelHeight { for x in 0..<page.pixelWidth where x >= 4 || y >= 4 {
                XCTAssertEqual(T021Fixture.pixel(actual,width: page.pixelWidth,x: x,y: y),
                    T021Fixture.pixel(expected,width: page.pixelWidth,x: x,y: y))
            } }
            try assertCandidate(c,f)
        }
    }
    func testUnsupportedRotationUserUnitAndInvalidCropFailSafely() throws {
        for spec in [T021Fixture.Spec(rotation: 45), .init(userUnit: "2"), .init(inset: -1), .init(inset: 16)] {
            var f = T021Fixture.make(specs: [spec]); f.request.regions = [.init(pageID: f.request.pageIDs[0],rect: .init(x: 1,y: 1,width: 1,height: 1))]
            reject(.unsupportedGeometry) { _ = try self.prepare(f) }
        }
    }
    func testMalformedPDFWithMatchingSourceHashRefuses() {
        var f = T021Fixture.make(); f.bytes = Data("%PDF-1.4\nmalformed".utf8); f.request.binding.baseSHA256 = T021Fixture.hash(f.bytes)
        reject(.invalidPDF) { _ = try self.prepare(f) }
    }
    func testEmptyDuplicateAndWrongCountPageIDsRefuse() {
        let base = T021Fixture.make()
        for ids in [[UUID](), [base.request.pageIDs[0],base.request.pageIDs[0]], Array(base.request.pageIDs.dropLast())] {
            var f = base; f.request.pageIDs = ids; reject(.invalidRequest) { _ = try self.prepare(f) }
        }
    }
    func testEmptyRegionsOrUnknownRegionPageRefuse() {
        var f = T021Fixture.make(); f.request.regions = []
        reject(.invalidRequest) { _ = try self.prepare(f) }
        f = T021Fixture.make(); f.request.regions[0].pageID = UUID()
        reject(.invalidRequest) { _ = try self.prepare(f) }
    }
    func testNonfiniteNegativeEmptyAndOutOfPageRegionsRefuse() {
        let base = T021Fixture.make()
        for rect in [RedactionPrototypeRect(x: .nan,y: 1,width: 1,height: 1), .init(x: 1,y: .infinity,width: 1,height: 1),
                     .init(x: -1,y: 1,width: 1,height: 1), .init(x: 1,y: 1,width: 0,height: 1),
                     .init(x: 1,y: 1,width: 1,height: -1), .init(x: 31,y: 1,width: 2,height: 1),
                     .init(x: 1,y: 23,width: 1,height: 2), .init(x: 1,y: 1,width: .greatestFiniteMagnitude,height: 1)] {
            var f = base; f.request.regions[0].rect = rect; reject(.invalidRequest) { _ = try self.prepare(f) }
        }
    }
    func testUnsupportedDPIAndInvalidMarginsRefuseWithoutFallback() {
        let base = T021Fixture.make()
        for dpi in [0, -72, 73, 300, .nan, .infinity] as [Double] {
            var f = base; f.request.render.dpi = dpi; reject(.invalidRequest) { _ = try self.prepare(f) }
        }
        for margin in [0,-1,17,Int.max] {
            var f = base; f.request.render.edgeMarginPixels = margin; reject(.invalidRequest) { _ = try self.prepare(f) }
        }
    }
    func testMalformedHashLengthsAndActualSourceMismatchRefuse() {
        let base = T021Fixture.make()
        for hash in [Data(),Data(repeating: 1,count: 31),Data(repeating: 1,count: 33)] {
            var f = base; f.request.binding.baseSHA256 = hash; reject(.invalidRequest) { _ = try self.prepare(f) }
        }
        var changed = base; changed.request.binding.baseSHA256 = Data(repeating: 9,count: 32)
        reject(.sourceChanged) { _ = try self.prepare(changed) }
    }
    func testRefusedOrMissingConsentNeverReturnsCandidate() throws {
        let f = T021Fixture.make(), r = try prepare(f)
        reject(.consentRequired) { _ = try self.lane { try RedactionPrototype.apply(f.bytes,request: f.request,review: r,consent: nil,safePoint: {}) } }
    }
    func testConsentMustNameEveryLossIncludingUnsanitizedPrivateOriginals() throws {
        let f = T021Fixture.make(), r = try prepare(f)
        for loss in RedactionPrototypeLoss.allCases {
            var consent = T021Fixture.consent(r); consent.acknowledgedLosses.remove(loss)
            reject(.consentMismatch) { _ = try self.lane { try RedactionPrototype.apply(f.bytes,request: f.request,review: r,consent: consent,safePoint: {}) } }
        }
    }
    func testConsentCannotBeReboundToAnotherReview() throws {
        let f = T021Fixture.make(), r = try prepare(f)
        var consent = T021Fixture.consent(r); consent.reviewed.request.binding.operationID = UUID()
        reject(.consentMismatch) { _ = try self.lane { try RedactionPrototype.apply(f.bytes,request: f.request,review: r,consent: consent,safePoint: {}) } }
    }
    func testIndependentRequestOperationIDCannotBeReplacedByProducerReviewBinding() throws {
        let f = T021Fixture.make(), r = try prepare(f)
        var changed = f.request; changed.binding.operationID = UUID()
        reject(.bindingMismatch) { _ = try self.lane { try RedactionPrototype.apply(f.bytes,request: changed,review: r,consent: T021Fixture.consent(r),safePoint: {}) } }
    }
    func testIndependentRequestRevisionIDCannotBeReplacedByProducerReviewBinding() throws {
        let f = T021Fixture.make(), r = try prepare(f)
        var changed = f.request; changed.binding.baseRevisionID = UUID()
        reject(.bindingMismatch) { _ = try self.lane { try RedactionPrototype.apply(f.bytes,request: changed,review: r,consent: T021Fixture.consent(r),safePoint: {}) } }
    }
    func testIndependentRequestSourceHashCannotBeReplacedByProducerReviewBinding() throws {
        let f = T021Fixture.make(), r = try prepare(f)
        var changed = f.request; changed.binding.baseSHA256 = Data(repeating: 8,count: 32)
        reject(.sourceChanged) { _ = try self.lane { try RedactionPrototype.apply(f.bytes,request: changed,review: r,consent: T021Fixture.consent(r),safePoint: {}) } }
    }
    func testIndependentRequestPageOrderCannotBeReplacedByProducerReviewBinding() throws {
        let f = T021Fixture.make(), r = try prepare(f)
        var changed = f.request; changed.pageIDs.swapAt(0,1)
        reject(.reviewMismatch) { _ = try self.lane { try RedactionPrototype.apply(f.bytes,request: changed,review: r,consent: T021Fixture.consent(r),safePoint: {}) } }
    }
    func testIndependentRequestRegionsCannotBeReplacedByProducerReviewBinding() throws {
        let f = T021Fixture.make(), r = try prepare(f)
        var changed = f.request; changed.regions[0].rect.x += 1
        reject(.reviewMismatch) { _ = try self.lane { try RedactionPrototype.apply(f.bytes,request: changed,review: r,consent: T021Fixture.consent(r),safePoint: {}) } }
    }
    func testIndependentRequestDPICannotBeReplacedByProducerReviewBinding() throws {
        let f = T021Fixture.make(), r = try prepare(f)
        var changed = f.request; changed.render.dpi = 144
        reject(.reviewMismatch) { _ = try self.lane { try RedactionPrototype.apply(f.bytes,request: changed,review: r,consent: T021Fixture.consent(r),safePoint: {}) } }
    }
    func testIndependentRequestMarginCannotBeReplacedByProducerReviewBinding() throws {
        let f = T021Fixture.make(), r = try prepare(f)
        var changed = f.request; changed.render.edgeMarginPixels = 2
        reject(.reviewMismatch) { _ = try self.lane { try RedactionPrototype.apply(f.bytes,request: changed,review: r,consent: T021Fixture.consent(r),safePoint: {}) } }
    }
    func testIndependentRequestFillCannotBeReplacedByProducerReviewBinding() throws {
        let f = T021Fixture.make(), r = try prepare(f)
        var changed = f.request; changed.render.fill.red = 255
        reject(.reviewMismatch) { _ = try self.lane { try RedactionPrototype.apply(f.bytes,request: changed,review: r,consent: T021Fixture.consent(r),safePoint: {}) } }
    }
    func testIndependentRequestBackgroundCannotBeReplacedByProducerReviewBinding() throws {
        let f = T021Fixture.make(), r = try prepare(f)
        var changed = f.request; changed.render.background.red = 0
        reject(.reviewMismatch) { _ = try self.lane { try RedactionPrototype.apply(f.bytes,request: changed,review: r,consent: T021Fixture.consent(r),safePoint: {}) } }
    }
    func testIndependentRequestLimitsCannotBeReplacedByProducerReviewBinding() throws {
        let f = T021Fixture.make(), r = try prepare(f)
        var changed = f.request; changed.limits.maximumTotalPixels -= 1
        reject(.reviewMismatch) { _ = try self.lane { try RedactionPrototype.apply(f.bytes,request: changed,review: r,consent: T021Fixture.consent(r),safePoint: {}) } }
    }
    func testForgedReviewSourceGeometryAndMatchingForgedConsentStillRefuse() throws {
        let f = T021Fixture.make(), r = try prepare(f)
        var changed = r; changed.geometry[0].cropBox.x += 1
        reject(.reviewMismatch) { _ = try self.lane { try RedactionPrototype.apply(f.bytes,request: f.request,review: changed,consent: T021Fixture.consent(changed),safePoint: {}) } }
    }
    func testForgedReviewOutputGeometryAndMatchingForgedConsentStillRefuse() throws {
        let f = T021Fixture.make(), r = try prepare(f)
        var changed = r; changed.raster.pages[0].geometry.widthPoints += 1
        reject(.reviewMismatch) { _ = try self.lane { try RedactionPrototype.apply(f.bytes,request: f.request,review: changed,consent: T021Fixture.consent(changed),safePoint: {}) } }
    }
    func testForgedReviewPixelDimensionsAndMatchingForgedConsentStillRefuse() throws {
        let f = T021Fixture.make(), r = try prepare(f)
        var changed = r; changed.raster.pages[0].pixelWidth += 1
        reject(.reviewMismatch) { _ = try self.lane { try RedactionPrototype.apply(f.bytes,request: f.request,review: changed,consent: T021Fixture.consent(changed),safePoint: {}) } }
    }
    func testForgedReviewOutputPixelHashAndMatchingForgedConsentStillRefuse() throws {
        let f = T021Fixture.make(), r = try prepare(f)
        var changed = r; changed.raster.pages[0].sanitizedPixelSHA256 = Data(repeating: 3,count: 32)
        reject(.reviewMismatch) { _ = try self.lane { try RedactionPrototype.apply(f.bytes,request: f.request,review: changed,consent: T021Fixture.consent(changed),safePoint: {}) } }
    }
    func testForgedReviewSanitizedPNGAndMatchingForgedConsentStillRefuse() throws {
        let f = T021Fixture.make(), r = try prepare(f)
        var changed = r; changed.raster.pages[0].sanitizedPNG.append(0)
        reject(.reviewMismatch) { _ = try self.lane { try RedactionPrototype.apply(f.bytes,request: f.request,review: changed,consent: T021Fixture.consent(changed),safePoint: {}) } }
    }
    func testForgedReviewMaskAndMatchingForgedConsentStillRefuse() throws {
        let f = T021Fixture.make(), r = try prepare(f)
        var changed = r; changed.raster.pages[0].masks[0].width -= 1
        reject(.reviewMismatch) { _ = try self.lane { try RedactionPrototype.apply(f.bytes,request: f.request,review: changed,consent: T021Fixture.consent(changed),safePoint: {}) } }
    }
    func testForgedReviewPageIDAndMatchingForgedConsentStillRefuse() throws {
        let f = T021Fixture.make(), r = try prepare(f)
        var changed = r; changed.raster.pages[0].pageID = UUID()
        reject(.reviewMismatch) { _ = try self.lane { try RedactionPrototype.apply(f.bytes,request: f.request,review: changed,consent: T021Fixture.consent(changed),safePoint: {}) } }
    }
    func testForgedReviewMissingPageAndMatchingForgedConsentStillRefuse() throws {
        let f = T021Fixture.make(), r = try prepare(f)
        var changed = r; changed.raster.pages.removeLast()
        reject(.reviewMismatch) { _ = try self.lane { try RedactionPrototype.apply(f.bytes,request: f.request,review: changed,consent: T021Fixture.consent(changed),safePoint: {}) } }
    }
    func testForgedReviewLossDisclosureAndMatchingForgedConsentStillRefuse() throws {
        let f = T021Fixture.make(), r = try prepare(f)
        var changed = r; changed.losses.remove(.metadata)
        reject(.reviewMismatch) { _ = try self.lane { try RedactionPrototype.apply(f.bytes,request: f.request,review: changed,consent: T021Fixture.consent(changed),safePoint: {}) } }
    }
    func testApplyRehashesChangedSourceInsteadOfTrustingPreparedReview() throws {
        let f = T021Fixture.make(), r = try prepare(f)
        var bytes = f.bytes; bytes.append(0x20)
        reject(.sourceChanged) { _ = try self.lane { try RedactionPrototype.apply(bytes,request: f.request,review: r,consent: T021Fixture.consent(r),safePoint: {}) } }
    }
    func testForgedRasterBindingAndMatchingConsentCannotOverrideIndependentRequest() throws {
        let f = T021Fixture.make(), r = try prepare(f)
        var changed = r; changed.raster.binding.operationID = UUID()
        reject(.reviewMismatch) { _ = try self.lane { try RedactionPrototype.apply(f.bytes,request: f.request,review: changed,consent: T021Fixture.consent(changed),safePoint: {}) } }
    }
    func testInvalidOrRaisedPrototypeAndVerifierLimitsRefuse() {
        let base = T021Fixture.make()
        for key in [\RedactionPrototypeLimits.maximumSourceBytes, \.maximumPages, \.maximumRegions,
                    \.maximumPointExtent, \.maximumPixelsPerPage, \.maximumTotalPixels] {
            for value in [0, -1, Int.max] {
                var f = base; f.request.limits[keyPath: key] = value
                reject(.invalidLimits) { _ = try self.prepare(f) }
            }
        }
        var f = base; f.request.limits.verification.maximumPDFBytes += 1
        reject(.invalidLimits) { _ = try self.prepare(f) }
    }
    func testLoweredSourcePageRegionAndPointCapsRefuse() {
        let base = T021Fixture.make()
        var cases: [T021Fixture.Value] = []
        var f = base; f.request.limits.maximumSourceBytes = f.bytes.count - 1; cases.append(f)
        f = base; f.request.limits.maximumPages = 2; cases.append(f)
        f = base; f.request.limits.maximumRegions = 1; cases.append(f)
        f = base; f.request.limits.maximumPointExtent = 16; cases.append(f)
        for input in cases { reject(.resourceLimit) { _ = try self.prepare(input) } }
    }
    func testLoweredPageAndAggregatePixelCapsRefuseBeforeRasterAllocation() {
        var f = T021Fixture.make(); f.request.limits.maximumPixelsPerPage = 767
        reject(.resourceLimit) { _ = try self.prepare(f) }
        f = T021Fixture.make(); f.request.limits.maximumTotalPixels = 1_535
        reject(.resourceLimit) { _ = try self.prepare(f) }
    }
    func testHugeClaimedGeometryRefusesBeforeAnyRasterAllocation() {
        var f = T021Fixture.make(specs: [.init(width: 2_000_000_000,height: 2_000_000_000)])
        f.request.regions = [.init(pageID: f.request.pageIDs[0],rect: .init(x: 1,y: 1,width: 1,height: 1))]
        reject(.resourceLimit) { _ = try self.prepare(f) }
    }
    func testLoweredOutputPDFLimitPreventsCandidate() throws {
        var f = T021Fixture.make(); f.request.limits.verification.maximumPDFBytes = 100
        let r = try prepare(f)
        XCTAssertThrowsError(try apply(f,r)) { XCTAssertEqual($0 as? RuntimeRasterVerificationError, .resourceLimit) }
    }
    func testEntryCancellationPropagatesExactCallerError() {
        let f = T021Fixture.make()
        XCTAssertThrowsError(try lane { try RedactionPrototype.prepare(f.bytes,request: f.request,safePoint: { throw Stop.requested }) }) {
            XCTAssertEqual($0 as? Stop, .requested)
        }
    }
    func testApplyEntryCancellationNeverReturnsCandidate() throws {
        let f = T021Fixture.make(), r = try prepare(f)
        XCTAssertThrowsError(try lane { try RedactionPrototype.apply(f.bytes,request: f.request,review: r,consent: T021Fixture.consent(r),safePoint: { throw Stop.requested }) }) {
            XCTAssertEqual($0 as? Stop, .requested)
        }
    }

    #if DEBUG
    func testRealPipelineObservationsProveOnePageAtATimeAndSanitizeBeforeEncoding() throws {
        let f = T021Fixture.make(), r = try prepare(f)
        var events: [RedactionPrototypeEvent] = []
        let c = try lane { try RedactionPrototype.apply(f.bytes,request: f.request,review: r,consent: T021Fixture.consent(r),safePoint: {},observe: { events.append($0) }) }
        var prefix: [RedactionPrototypeEvent] = [.sourceValidated]
        for i in 0..<3 { prefix += [.renderBegan(i),.pixelsSanitized(i),.pageEncoded(i),.renderEnded(i)] }
        prefix.append(.verifierEntered)
        XCTAssertEqual(Array(events.prefix(prefix.count)), prefix)
        for page in 0..<3 {
            for stage in [RuntimeRasterNativeStage.pngDecode,.bmpDecode,.coreGraphicsDraw,.pdfKitDraw] {
                XCTAssertTrue(events.contains(.verifierNative(stage,page)))
            }
        }
        XCTAssertEqual(Array(events.suffix(2)), [.verified,.candidateReady])
        try assertCandidate(c,f)
    }
    func testCancellationDuringSecondPageCannotReachVerifierOrCandidate() throws {
        try cancelAt(.renderBegan(1), forbidden: .verifierEntered)
    }
    func testCancellationAfterSanitizingCannotEncodeThatPage() throws {
        try cancelAt(.pixelsSanitized(0), forbidden: .pageEncoded(0))
    }
    func testCancellationImmediatelyAfterVerificationCannotReturnCandidate() throws {
        try cancelAt(.verified, forbidden: .candidateReady)
    }
    func testTrailingByteFaultIsRefusedByActualIndependentVerifier() throws {
        try fault(.appendTrailingByte, expected: .unaccountedBytes)
    }
    func testCorruptSecondImageIsRefusedByActualIndependentVerifier() throws {
        try fault(.corruptImage(pageIndex: 1), expected: .pixelHashMismatch)
    }
    func testActualPNGAndBMPDecodePerturbationsPreventCandidate() throws {
        for stage in [RuntimeRasterNativeStage.pngDecode,.bmpDecode] {
            try fault(.verifierPixel(stage: stage,pageIndex: 1), expected: .pixelHashMismatch)
        }
    }
    func testBothActualRendererPerturbationsPreventCandidate() throws {
        for stage in [RuntimeRasterNativeStage.coreGraphicsDraw,.pdfKitDraw] {
            try fault(.verifierPixel(stage: stage,pageIndex: 1), expected: .renderMismatch)
        }
    }
    func testQualificationFaultAndCallbacksDoNotLeakIntoNextOrdinaryCall() throws {
        let f = T021Fixture.make(), r = try prepare(f)
        var events: [RedactionPrototypeEvent] = []
        XCTAssertThrowsError(try lane { try RedactionPrototype.apply(f.bytes,request: f.request,review: r,consent: T021Fixture.consent(r),safePoint: {},observe: { events.append($0) },fault: .appendTrailingByte) })
        let frozen = events
        let c = try apply(f,r); try assertCandidate(c,f)
        XCTAssertEqual(events,frozen)
    }
    #endif
    func testSourceDataRemainsByteIdenticalAfterPrepareAndApply() throws {
        let f = T021Fixture.make(), original = f.bytes
        _ = try apply(f,prepare(f))
        XCTAssertEqual(f.bytes,original); XCTAssertEqual(T021Fixture.hash(f.bytes), f.request.binding.baseSHA256)
    }

    // The following tests compose production worker source with the EXISTING
    // host-only safe publisher in the test process. They do not claim signed XPC E2E.
    func testOwnedFixturePublishesOnlyVerifiedCandidateThroughExistingNewCopyPublisher() async throws {
        let f = T021Fixture.make(), files = try await T021OwnedPublication.make(f.bytes)
        defer { files.removeOwnedRoot() }
        let c = try apply(f,prepare(f))
        let receipt = try await files.publish(c)
        XCTAssertEqual(try Data(contentsOf: files.destination),c.pdf)
        XCTAssertEqual(receipt.outputSHA256,T021Fixture.hex(c.pdf))
        XCTAssertEqual(try Data(contentsOf: files.source),f.bytes)
        XCTAssertNil(receipt.backupURL)
        try assertCandidate(c,f)
    }
    func testRefusedConsentLeavesOwnedDestinationAndPrivateArtifactAbsent() async throws {
        let f = T021Fixture.make(), files = try await T021OwnedPublication.make(f.bytes)
        defer { files.removeOwnedRoot() }
        let r = try prepare(f)
        do {
            let c = try lane { try RedactionPrototype.apply(f.bytes,request: f.request,review: r,consent: nil,safePoint: {}) }
            _ = try await files.publish(c)
            XCTFail("Refused consent produced a publishable candidate")
        } catch { XCTAssertEqual(error as? RedactionPrototypeError,.consentRequired) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.destination.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.artifact.path))
        XCTAssertEqual(try Data(contentsOf: files.source),f.bytes)
    }
    #if DEBUG
    func testIndependentVerificationFailureLeavesOwnedDestinationAndArtifactAbsent() async throws {
        let f = T021Fixture.make(), files = try await T021OwnedPublication.make(f.bytes)
        defer { files.removeOwnedRoot() }
        let r = try prepare(f)
        do {
            let c = try lane { try RedactionPrototype.apply(f.bytes,request: f.request,review: r,consent: T021Fixture.consent(r),safePoint: {},observe: { _ in },fault: .appendTrailingByte) }
            _ = try await files.publish(c)
            XCTFail("Verification failure reached publisher")
        } catch { XCTAssertEqual(error as? RuntimeRasterVerificationError,.unaccountedBytes) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.destination.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.artifact.path))
        XCTAssertEqual(try Data(contentsOf: files.source),f.bytes)
    }
    #endif
    func testExistingDestinationSourceAndHardlinkCollisionRemainUntouched() async throws {
        let f = T021Fixture.make(), files = try await T021OwnedPublication.make(f.bytes)
        defer { files.removeOwnedRoot() }
        let c = try apply(f,prepare(f))
        let sentinel = Data("OWNED_EXISTING_DESTINATION".utf8)
        try sentinel.write(to: files.destination,options: .withoutOverwriting)
        for destination in [files.destination,files.source] {
            do { _ = try await files.publish(c,to: destination); XCTFail("Collision published") }
            catch { XCTAssertEqual((error as? OperationError)?.code,.nameCollision) }
        }
        let alias = files.root.appendingPathComponent("source-alias.pdf")
        try FileManager.default.linkItem(at: files.source,to: alias)
        do { _ = try await files.publish(c,to: alias); XCTFail("Hardlink alias published") }
        catch { XCTAssertEqual((error as? OperationError)?.code,.nameCollision) }
        XCTAssertEqual(try Data(contentsOf: files.destination),sentinel)
        XCTAssertEqual(try Data(contentsOf: files.source),f.bytes)
        XCTAssertEqual(try Data(contentsOf: alias),f.bytes)
    }
    func testChangedOwnedSourceBlocksPublicationAfterCandidateVerification() async throws {
        let f = T021Fixture.make(), files = try await T021OwnedPublication.make(f.bytes)
        defer { files.removeOwnedRoot() }
        let c = try apply(f,prepare(f)), changed = Data("OWNED_CHANGED_SOURCE".utf8)
        try changed.write(to: files.source)
        do { _ = try await files.publish(c); XCTFail("Changed source published") }
        catch { XCTAssertEqual((error as? OperationError)?.code,.sourceChanged) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.destination.path))
        XCTAssertEqual(try Data(contentsOf: files.source),changed)
    }

    func testVisibleAnnotationOrWidgetWithoutQualifiedAppearanceRenderingRefuses() {
        let original = T021Fixture.make()
        var f = original
        // Equal-length source mutation preserves every xref offset and stream Length.
        let old = Data("/F 2".utf8), new = Data("/F 0".utf8)
        while let range = f.bytes.range(of: old) { f.bytes.replaceSubrange(range,with: new) }
        f.request.binding.baseSHA256 = T021Fixture.hash(f.bytes)
        reject(.unsupportedSource) { _ = try self.prepare(f) }
    }
    func testPrepareCancellationAtBoundedWorkPointPropagatesWithoutReview() {
        let f = T021Fixture.make(specs: [.init(width: 512,height: 512)])
        var checks = 0
        XCTAssertThrowsError(try lane { try RedactionPrototype.prepare(f.bytes,request: f.request,safePoint: {
            checks += 1; if checks == 8 { throw Stop.requested }
        }) }) { XCTAssertEqual($0 as? Stop,.requested) }
        XCTAssertEqual(checks,8)
    }

    func testHardPageAndRegionCapsRejectOversizedRequests() {
        let many = T021Fixture.make(specs: Array(repeating: T021Fixture.Spec(),count: 9))
        reject(.resourceLimit) { _ = try self.prepare(many) }
        var f = T021Fixture.make()
        f.request.regions = Array(repeating: f.request.regions[0],count: 257)
        reject(.resourceLimit) { _ = try self.prepare(f) }
    }
    func testLoweredVerifierPixelCapAlsoBoundsProducerPreparation() {
        var f = T021Fixture.make(); f.request.limits.verification.maximumPixelsPerPage = 100
        reject(.resourceLimit) { _ = try self.prepare(f) }
    }
    func testEncryptedSourceRefusesWithoutPasswordFallback() throws {
        var f = T021Fixture.make()
        f.bytes = try lane {
            let document = try XCTUnwrap(PDFDocument(data: f.bytes))
            return try XCTUnwrap(document.dataRepresentation(options: [
                PDFDocumentWriteOption.userPasswordOption: "t021-synthetic-user",
                PDFDocumentWriteOption.ownerPasswordOption: "t021-synthetic-owner"]))
        }
        XCTAssertTrue(try lane { try XCTUnwrap(PDFDocument(data: f.bytes)).isEncrypted })
        f.request.binding.baseSHA256 = T021Fixture.hash(f.bytes)
        reject(.unsupportedSource) { _ = try self.prepare(f) }
    }

    func testTransparentSourceAreasReceiveReviewedOpaqueBackgroundOnUnmarkedPages() throws {
        var f = T021Fixture.make()
        let old = Data(" re f".utf8), new = Data(" re n".utf8)
        // Equal-length no-fill source mutation; source objects/xrefs remain intact.
        while let range = f.bytes.range(of: old) { f.bytes.replaceSubrange(range,with: new) }
        f.request.binding.baseSHA256 = T021Fixture.hash(f.bytes)
        f.request.render.background = .init(red: 0,green: 255,blue: 255)
        let r = try prepare(f), c = try apply(f,r)
        let pixels = try T021Fixture.decode(r.raster.pages[1].sanitizedPNG)
        for y in 0..<pixels.height { for x in 0..<pixels.width {
            XCTAssertEqual(T021Fixture.pixel(pixels.rgb,width: pixels.width,x: x,y: y),[0,255,255])
        } }
        try assertCandidate(c,f)
    }

    private enum Stop: Error, Equatable { case requested, laneBusy }
    private func lane<T>(_ body: () throws -> T) throws -> T {
        let id = UUID()
        guard NativeExecutionLane.reserve(id) else { throw Stop.laneBusy }
        defer { NativeExecutionLane.release(id) }
        return try NativeExecutionLane.queue.sync {
            guard NativeExecutionLane.begin(id) else { throw Stop.laneBusy }
            defer { NativeExecutionLane.end(id) }
            return try autoreleasepool(invoking: body)
        }
    }
    private func prepare(_ f: T021Fixture.Value) throws -> RedactionPrototypeReview {
        try lane { try RedactionPrototype.prepare(f.bytes,request: f.request,safePoint: {}) }
    }
    private func apply(_ f: T021Fixture.Value, _ r: RedactionPrototypeReview) throws -> RedactionPrototype.Candidate {
        try lane { try RedactionPrototype.apply(f.bytes,request: f.request,review: r,consent: T021Fixture.consent(r),safePoint: {}) }
    }
    private func reject(_ expected: RedactionPrototypeError, file: StaticString = #filePath, line: UInt = #line,
                        _ work: () throws -> Void) {
        XCTAssertThrowsError(try work(),file: file,line: line) { XCTAssertEqual($0 as? RedactionPrototypeError,expected,file: file,line: line) }
    }
    private func assertCandidate(_ c: RedactionPrototype.Candidate, _ f: T021Fixture.Value,
                                 file: StaticString = #filePath, line: UInt = #line) throws {
        let actual = try lane { try RuntimeOutputVerifier.verify(c.pdf,manifest: c.review.raster,
            expectedBinding: f.request.binding,limits: f.request.limits.verification,safePoint: {}) }
        XCTAssertEqual(c.verification,actual,file: file,line: line)
        XCTAssertEqual(actual.binding,f.request.binding,file: file,line: line)
        XCTAssertEqual(actual.pdfSHA256,T021Fixture.hash(c.pdf),file: file,line: line)
        XCTAssertEqual(actual.pages.map(\.pageID),f.request.pageIDs,file: file,line: line)
        XCTAssertEqual(actual.byteCount,c.pdf.count,file: file,line: line)
    }
    #if DEBUG
    private func cancelAt(_ event: RedactionPrototypeEvent, forbidden: RedactionPrototypeEvent) throws {
        let f = T021Fixture.make(), r = try prepare(f)
        var cancelled = false, events: [RedactionPrototypeEvent] = []
        XCTAssertThrowsError(try lane { try RedactionPrototype.apply(f.bytes,request: f.request,review: r,consent: T021Fixture.consent(r),
            safePoint: { if cancelled { throw Stop.requested } },observe: { events.append($0); if $0 == event { cancelled = true } }) }) {
                XCTAssertEqual($0 as? Stop,.requested)
        }
        XCTAssertTrue(events.contains(event)); XCTAssertFalse(events.contains(forbidden)); XCTAssertFalse(events.contains(.candidateReady))
    }
    private func fault(_ fault: RedactionPrototypeFault, expected: RuntimeRasterVerificationError) throws {
        let f = T021Fixture.make(), r = try prepare(f)
        var events: [RedactionPrototypeEvent] = []
        XCTAssertThrowsError(try lane { try RedactionPrototype.apply(f.bytes,request: f.request,review: r,consent: T021Fixture.consent(r),safePoint: {},observe: { events.append($0) },fault: fault) }) {
            XCTAssertEqual($0 as? RuntimeRasterVerificationError,expected)
        }
        XCTAssertTrue(events.contains(.verifierEntered)); XCTAssertFalse(events.contains(.verified)); XCTAssertFalse(events.contains(.candidateReady))
    }
    #endif
}

private nonisolated struct T021OwnedPublication: Sendable {
    let root: URL
    let source: URL
    let destination: URL
    let artifact: URL
    let publisher: OutputPublisher
    let selection: FileAccessSelection
    let fingerprint: FileAccessFingerprint

    static func make(_ bytes: Data) async throws -> Self {
        let root = try physicalTestTemporaryDirectory().appendingPathComponent("T021-owned-\(UUID().uuidString)",isDirectory: true)
        try FileManager.default.createDirectory(at: root,withIntermediateDirectories: false,attributes: [.posixPermissions: 0o700])
        do {
            let source = root.appendingPathComponent("selected-source.pdf"), workspace = root.appendingPathComponent("private",isDirectory: true)
            try FileManager.default.createDirectory(at: workspace,withIntermediateDirectories: false,attributes: [.posixPermissions: 0o700])
            try bytes.write(to: source,options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0o600],ofItemAtPath: source.path)
            let selection = FileAccessSelection(id: UUID(),selectedURL: source,role: .sourceRead)
            let grants = FileGrantStore()
            let observed = try await grants.readSnapshot(for: selection,operationID: UUID())
            let publisher = OutputPublisher(grants: grants,privateWorkspaceURL: workspace,
                ioObserver: FileAccessNoopIOObserver(),diagnostics: T021Diagnostics())
            return Self(root: root,source: source,destination: root.appendingPathComponent("new-copy.pdf"),
                artifact: workspace.appendingPathComponent("verified-input.pdf"),publisher: publisher,
                selection: selection,fingerprint: observed.fingerprint)
        } catch { try? FileManager.default.removeItem(at: root); throw error }
    }
    func publish(_ candidate: RedactionPrototype.Candidate, to selected: URL? = nil) async throws -> OutputPublicationReceipt {
        // Test-only composition after production apply succeeded. No fabricated candidate.
        // Production routing must also authenticate the worker receipt and actual FD readback.
        if !FileManager.default.fileExists(atPath: artifact.path) {
            try candidate.pdf.write(to: artifact,options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0o600],ofItemAtPath: artifact.path)
        }
        return try await publisher.publish(.init(transactionID: UUID(),source: selection,expectedSource: fingerprint,
            destination: .init(id: UUID(),selectedOutputURL: selected ?? destination),
            artifact: .init(url: artifact,sha256: candidate.verification.pdfSHA256.map { String(format: "%02x", $0) }.joined(),
                byteCount: Int64(candidate.verification.byteCount),verificationID: candidate.verification.binding.operationID),intent: .newCopy))
    }
    func removeOwnedRoot() { try? FileManager.default.removeItem(at: root) }
}
private nonisolated struct T021Diagnostics: OutputPublicationDiagnosticSink {
    func emit(_ diagnostic: RedactedDiagnostic) async {}
}
