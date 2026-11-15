import Foundation
import CryptoKit
import CoreGraphics
import ImageIO
import PDFKit
import XCTest
@testable import LDUPdf

/// T020 source-only behavioral RED contracts. No production PDF producer is used.
/// Native execution: NOT RUN. Keep this class unchanged for the later GREEN run.
@MainActor final class RuntimeOutputVerifierTests: XCTestCase {
    func testAcceptsPatternedOpaqueRGBAndReturnsEvidenceForExactBytes() throws {
        let fixture = try T020Fixture.make()
        try assertAccept(fixture)
    }

    func testAcceptsOrderedMixedSizeMultipageAndUnmarkedPages() throws {
        let pages = [T020Fixture.Page.pattern(width: 7, height: 3, seed: 1),
                     T020Fixture.Page.pattern(width: 2, height: 9, seed: 2),
                     T020Fixture.Page.pattern(width: 5, height: 4, seed: 3)]
        let fixture = try T020Fixture.make(pages: pages)
        XCTAssertTrue(fixture.manifest.pages.allSatisfy { $0.masks.isEmpty })
        try assertAccept(fixture)
    }

    func testAcceptsNonSquarePixelsAndFractionalPointGeometry() throws {
        var page = T020Fixture.Page.pattern(width: 9, height: 4)
        page.geometry = .init(widthPoints: 72.125, heightPoints: 36.5)
        try assertAccept(T020Fixture.make(pages: [page]))
    }

    func testAcceptsVerifiedPartialAndWholePageDestructiveMasks() throws {
        var first = T020Fixture.Page.pattern(width: 8, height: 6)
        first.masks = [.init(x: 2, y: 1, width: 3, height: 4,
                             fill: .init(red: 0, green: 0, blue: 0))]
        first.applyMasks()
        var second = T020Fixture.Page.pattern(width: 3, height: 7)
        second.masks = [.init(x: 0, y: 0, width: 3, height: 7,
                              fill: .init(red: 255, green: 255, blue: 255))]
        second.applyMasks()
        try assertAccept(T020Fixture.make(pages: [first, second]))
    }

    func testAcceptsOverlappingMasksOnlyWhenFillValuesAgree() throws {
        var page = T020Fixture.Page.pattern(width: 8, height: 6)
        let cyan = RuntimeRasterRGB8(red: 0, green: 255, blue: 255)
        page.masks = [.init(x: 1, y: 1, width: 3, height: 3, fill: cyan),
                      .init(x: 3, y: 2, width: 3, height: 3, fill: cyan)]
        page.applyMasks()
        try assertAccept(T020Fixture.make(pages: [page]))
    }

    func testAcceptsAllRawPixelBytesIncludingPDFDelimiterLookalikes() throws {
        var page = T020Fixture.Page.pattern(width: 16, height: 2)
        let lookalike = Array("endstream\nendobj\nxref\n%%EOF\n%PIXELS".utf8)
        page.rgb.replaceSubrange(0..<lookalike.count, with: lookalike)
        // Delimiters INSIDE the exact-length image payload are pixels, not syntax.
        try assertAccept(T020Fixture.make(pages: [page]))
    }

    func testIndependentImageIOOracleHasKnownDimensionsRowsAndPixelHash() throws {
        let rgb: [UInt8] = [255, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 255]
        let png = try T020ImageIO.png(rgb: rgb, width: 2, height: 2)
        let decoded = try T020ImageIO.decode(png)
        XCTAssertEqual(decoded.width, 2)
        XCTAssertEqual(decoded.height, 2)
        XCTAssertEqual(decoded.rgb, rgb) // Red/green top; blue/white bottom.
        XCTAssertEqual(T020Fixture.hash(Data(decoded.rgb)), T020Fixture.hash(Data(rgb)))
    }

    func testSyntheticPDFHasIndependentNativePageAndAppearanceControls() throws {
        let fixture = try T020Fixture.make()
        let provider = try XCTUnwrap(CGDataProvider(data: fixture.pdf.bytes as CFData))
        let cg = try XCTUnwrap(CGPDFDocument(provider))
        let kit = try XCTUnwrap(PDFDocument(data: fixture.pdf.bytes))
        XCTAssertEqual(cg.numberOfPages, 1)
        XCTAssertEqual(kit.pageCount, 1)
        XCTAssertEqual(cg.page(at: 1)?.getBoxRect(.mediaBox), CGRect(x: 0, y: 0, width: 5, height: 3))
        XCTAssertEqual(kit.page(at: 0)?.bounds(for: .mediaBox), CGRect(x: 0, y: 0, width: 5, height: 3))
        let expected = try T020ImageIO.decode(fixture.manifest.pages[0].sanitizedPNG)
        XCTAssertEqual(try T020ImageIO.renderCG(fixture.pdf.bytes, width: 5, height: 3), expected.rgb)
        XCTAssertEqual(try T020ImageIO.renderPDFKit(fixture.pdf.bytes, width: 5, height: 3), expected.rgb)
    }

    func testOperationRevisionAndBaseHashMustMatchIndependentExpectedBinding() throws {
        let fixture = try T020Fixture.make()
        var bindings = [fixture.manifest.binding, fixture.manifest.binding, fixture.manifest.binding]
        bindings[0].operationID = UUID()
        bindings[1].baseRevisionID = UUID()
        bindings[2].baseSHA256 = Data(repeating: 0x77, count: 32)
        for binding in bindings {
            assertReject(fixture, .bindingMismatch, expectedBinding: binding)
        }
    }

    func testMalformedManifestHashesAndEmptyOrDuplicatePageIDsRefuse() throws {
        let fixture = try T020Fixture.make()
        for hash in [Data(), Data(repeating: 1, count: 31), Data(repeating: 1, count: 33)] {
            var changed = fixture
            changed.manifest.binding.baseSHA256 = hash
            assertReject(changed, .invalidManifest, expectedBinding: changed.manifest.binding)
            changed = fixture
            changed.manifest.pages[0].sanitizedPixelSHA256 = hash
            assertReject(changed, .invalidManifest)
        }
        var empty = fixture
        empty.manifest.pages = []
        assertReject(empty, .invalidManifest)
        var duplicate = try T020Fixture.make(pages: [.pattern(), .pattern(seed: 2)])
        duplicate.manifest.pages[1].pageID = duplicate.manifest.pages[0].pageID
        assertReject(duplicate, .invalidManifest)
    }

    func testManifestRequiresFinitePositiveBoundedPointGeometry() throws {
        let fixture = try T020Fixture.make()
        for number in [0, -1, .nan, .infinity, -.infinity, 14_400.001] as [Double] {
            var changed = fixture
            changed.manifest.pages[0].geometry.widthPoints = number
            assertReject(changed, .invalidManifest)
            changed = fixture
            changed.manifest.pages[0].geometry.heightPoints = number
            assertReject(changed, .invalidManifest)
        }
    }

    func testManifestRequiresPositivePixelDimensionsBeforeMultiplication() throws {
        let fixture = try T020Fixture.make()
        for dimension in [0, -1, Int.min] {
            var changed = fixture
            changed.manifest.pages[0].pixelWidth = dimension
            assertReject(changed, .invalidManifest)
        }
        var overflow = fixture
        overflow.manifest.pages[0].pixelWidth = Int.max
        overflow.manifest.pages[0].pixelHeight = Int.max
        assertReject(overflow, .resourceLimit)
    }

    func testMalformedOrTruncatedPDFHasStableError() throws {
        let fixture = try T020Fixture.make()
        for bytes in [Data(), Data("not a PDF".utf8), Data("%PDF-1.4\n".utf8)] {
            assertReject(fixture, .invalidPDF, bytes: bytes)
        }
        var broken = fixture.pdf
        broken.objects[0] = Data("<< /Type /Catalog /Pages 2 0 R".utf8)
        assertReject(fixture, .invalidPDF, bytes: broken.bytes)
        assertReject(fixture, .invalidPDF, bytes: Data(fixture.pdf.bytes.dropLast(7)))
    }

    func testWrongHeaderVersionAndBinaryHeaderCommentRefuse() throws {
        let fixture = try T020Fixture.make()
        var pdf = fixture.pdf
        pdf.header = Data("%PDF-1.7\n".utf8)
        assertReject(fixture, .unsupportedStructure, bytes: pdf.bytes)
        pdf.header = Data("%PDF-1.4\n%HIDDEN_HEADER_CANARY\n".utf8)
        assertReject(fixture, .unaccountedBytes, bytes: pdf.bytes)
    }

    func testExtraReachableAndUnreachableObjectsAndStreamsRefuse() throws {
        let fixture = try T020Fixture.make()
        for extra in [Data("(UNREACHABLE_SECRET)".utf8),
                      Data("<< /Type /Catalog /Pages 2 0 R >>".utf8),
                      T020Fixture.stream("", Data("HIDDEN_STREAM".utf8))] {
            var pdf = fixture.pdf
            pdf.objects.append(extra)
            assertReject(fixture, .unexpectedObject, bytes: pdf.bytes)
        }
        // The extra object is still forbidden when an unknown catalog key reaches it.
        var reachable = fixture.pdf
        reachable.objects.append(Data("<< /Type /Metadata >>".utf8))
        reachable.objects[0] = Data("<< /Type /Catalog /Pages 2 0 R /Metadata 6 0 R >>".utf8)
        assertReject(fixture, .unexpectedObject, bytes: reachable.bytes)
    }

    func testUnindexedObjectsInterObjectGapsAndTrailingBytesRefuse() throws {
        let fixture = try T020Fixture.make()
        for gap in ["6 0 obj\n(HIDDEN)\nendobj\n", "%COMMENT_SECRET\n", " ", "\n", "\u{0}"] {
            var pdf = fixture.pdf
            pdf.gapBeforeXref = Data(gap.utf8)
            assertReject(fixture, .unaccountedBytes, bytes: pdf.bytes)
        }
        for tail in [" ", "\n", "%SECRET\n", "6 0 obj\n(SECRET)\nendobj\n"] {
            var pdf = fixture.pdf
            pdf.afterEOF = Data(tail.utf8)
            assertReject(fixture, .unaccountedBytes, bytes: pdf.bytes)
        }
    }

    func testCommentsAndLiteralOrHexStringReservoirsInDictionariesRefuse() throws {
        let fixture = try T020Fixture.make()
        for entry in ["/Secret (LITERAL_CANARY)", "/Secret <48494444454e>",
                      "%COMMENT_CANARY\n", "/UnusedName /SECRET"] {
            var pdf = fixture.pdf
            pdf.objects[0] = Data("<< /Type /Catalog /Pages 2 0 R \(entry) >>".utf8)
            assertReject(fixture, .unsupportedStructure, bytes: pdf.bytes)
        }
    }

    func testMetadataActionsAttachmentsFormsLayersAndAnnotationsRefuse() throws {
        let fixture = try T020Fixture.make()
        let catalogEntries = ["/Metadata 4 0 R", "/OpenAction 4 0 R", "/AA << /O 4 0 R >>",
                              "/Names << /EmbeddedFiles 4 0 R >>", "/AcroForm 4 0 R",
                              "/OCProperties 4 0 R", "/Outlines 4 0 R", "/PieceInfo 4 0 R"]
        for entry in catalogEntries {
            var pdf = fixture.pdf
            pdf.objects[0] = Data("<< /Type /Catalog /Pages 2 0 R \(entry) >>".utf8)
            assertReject(fixture, .unsupportedStructure, bytes: pdf.bytes)
        }
        for entry in ["/Annots [4 0 R]", "/Thumb 4 0 R", "/AA 4 0 R", "/Metadata 4 0 R"] {
            let pdf = fixture.pdf.addingPageEntry(entry)
            assertReject(fixture, .unsupportedStructure, bytes: pdf.bytes)
        }
    }

    func testForeignFontsImagesAndFormsOrAdditionalResourceNamesRefuse() throws {
        let fixture = try T020Fixture.make()
        for resources in ["<< /XObject << /Im0 4 0 R /Im1 4 0 R >> >>",
                          "<< /XObject << /Im0 4 0 R >> /Font << /F1 4 0 R >> >>",
                          "<< /XObject << /Im0 4 0 R >> /ExtGState << /GS 4 0 R >> >>",
                          "<< /XObject << /Im0 4 0 R >> /ColorSpace << /CS 4 0 R >> >>"] {
            let pdf = fixture.pdf.replacingPageResources(resources)
            assertReject(fixture, .unsupportedStructure, bytes: pdf.bytes)
        }
        for subtype in ["/Form", "/PS"] {
            let pdf = fixture.pdf.replacingImageToken("/Subtype /Image", with: "/Subtype \(subtype)")
            assertReject(fixture, .unsupportedStructure, bytes: pdf.bytes)
        }
    }

    func testFiltersAndDecodeParametersAreNeverSilentlyAdded() throws {
        let fixture = try T020Fixture.make()
        for entry in ["/Filter /FlateDecode", "/Filter /DCTDecode", "/Filter /JPXDecode",
                      "/Filter /ASCIIHexDecode", "/Filter [/FlateDecode /ASCII85Decode]",
                      "/DecodeParms << /Predictor 15 /Columns 5 >>"] {
            let pdf = fixture.pdf.addingImageEntry(entry)
            assertReject(fixture, .unsupportedFilter, bytes: pdf.bytes)
        }
        let filteredContent = fixture.pdf.withContent(T020Fixture.content(width: "5", height: "3"),
                                                       extra: "/Filter /FlateDecode")
        assertReject(fixture, .unsupportedFilter, bytes: filteredContent.bytes)
    }

    func testMaskAlphaICCDecodeAndImageAncillaryPayloadsRefuse() throws {
        let fixture = try T020Fixture.make()
        for entry in ["/Mask [0 0 0 0 0 0]", "/SMask 4 0 R", "/SMaskInData 1",
                      "/ImageMask true", "/Decode [1 0 1 0 1 0]", "/Alternates [4 0 R]",
                      "/Metadata 4 0 R", "/Intent /Perceptual", "/Interpolate true"] {
            assertReject(fixture, .unsupportedStructure, bytes: fixture.pdf.addingImageEntry(entry).bytes)
        }
        for color in ["[/ICCBased 4 0 R]", "/DeviceGray", "/DeviceCMYK", "[/Indexed /DeviceRGB 1 <000000ffffff>]"] {
            let pdf = fixture.pdf.replacingImageToken("/ColorSpace /DeviceRGB", with: "/ColorSpace \(color)")
            assertReject(fixture, .unsupportedStructure, bytes: pdf.bytes)
        }
        for bits in ["1", "16"] {
            let pdf = fixture.pdf.replacingImageToken("/BitsPerComponent 8", with: "/BitsPerComponent \(bits)")
            assertReject(fixture, .unsupportedStructure, bytes: pdf.bytes)
        }
    }

    func testUnexpectedContentOperatorsAndHiddenTextRefuse() throws {
        let fixture = try T020Fixture.make()
        let good = T020Fixture.content(width: "5", height: "3")
        for content in [good + "BT /F1 12 Tf 3 Tr (HIDDEN) Tj ET\n",
                        good + "0 0 0 rg 0 0 1 1 re f\n", good + "/Im0 Do\n",
                        "q\n5 0 0 3 0 0 cm\n/Im1 Do\nQ\n",
                        "q\n0 0 1 1 re W n\n5 0 0 3 0 0 cm\n/Im0 Do\nQ\n",
                        "q\n5 0 0 3 0 0 cm\n/Im0 Do\n", good + "%HIDDEN_COMMENT\n",
                        good + "(UNUSED_STRING)\n", good + "<48494444454e>\n"] {
            assertReject(fixture, .contentMismatch, bytes: fixture.pdf.withContent(content).bytes)
        }
    }

    func testImageAndContentLengthsAreExactWithNoIgnoredSuffixOrPrefix() throws {
        let fixture = try T020Fixture.make()
        for length in ["44", "46", "999", "4 0 R", "-1", "1.5"] {
            var pdf = fixture.pdf
            pdf.objects[3] = T020Fixture.stream(T020Fixture.imageDictionary(width: "5", height: "3"),
                Data(fixture.pages[0].rgb), length: length)
            assertReject(fixture, .invalidPDF, bytes: pdf.bytes)
        }
        for extra in [Data([0]), Data("\nSECRET".utf8)] {
            var pdf = fixture.pdf
            pdf.objects[3] = T020Fixture.stream(T020Fixture.imageDictionary(width: "5", height: "3"),
                Data(fixture.pages[0].rgb) + extra)
            assertReject(fixture, .invalidPDF, bytes: pdf.bytes)
        }
        var pdf = fixture.pdf
        let content = Data(T020Fixture.content(width: "5", height: "3").utf8)
        pdf.objects[4] = T020Fixture.stream("", content, length: String(content.count - 1))
        assertReject(fixture, .invalidPDF, bytes: pdf.bytes)
    }

    func testDuplicateKeysAndEscapedNamesAreRejectedBeforeNativeParsing() throws {
        let fixture = try T020Fixture.make()
        for (id, body) in [(1, "<< /Type /Catalog /Pages 2 0 R /Pages 2 0 R >>"),
                           (1, "<< /Type /Catalog /Pa#67es 2 0 R >>"),
                           (2, "<< /Type /Pages /Kids [3 0 R] /Count 1 /Count 1 >>")] {
            var pdf = fixture.pdf
            pdf.objects[id - 1] = Data(body.utf8)
            assertReject(fixture, .invalidPDF, bytes: pdf.bytes)
        }
        assertReject(fixture, .invalidPDF, bytes: fixture.pdf.addingImageEntry("/Length 45").bytes)
    }

    func testMalformedNumbersAndIntegerOverflowNeverReachAllocations() throws {
        let fixture = try T020Fixture.make()
        for token in ["nan", "inf", "1e309", "+5", "05", "5.", ".5", "5..0", "--5",
                      "99999999999999999999999999999999"] {
            let pdf = fixture.pdf.replacingImageToken("/Width 5", with: "/Width \(token)")
            assertReject(fixture, .invalidPDF, bytes: pdf.bytes)
        }
        let huge = fixture.pdf.replacingImageToken("/Width 5", with: "/Width 9223372036854775807")
            .replacingImageToken("/Height 3", with: "/Height 9223372036854775807")
        assertReject(fixture, .resourceLimit, bytes: huge.bytes)
        let zero = fixture.pdf.replacingImageToken("/Width 5", with: "/Width 0")
        assertReject(fixture, .invalidPDF, bytes: zero.bytes)
    }

    func testXrefOffsetLengthGenerationAndFreeEntriesMustBeExact() throws {
        let fixture = try T020Fixture.make()
        var offset = fixture.pdf
        offset.offsetOverrides[4] = 1
        assertReject(fixture, .xrefMismatch, bytes: offset.bytes)
        var start = fixture.pdf
        start.startXrefAdjustment = 1
        assertReject(fixture, .xrefMismatch, bytes: start.bytes)
        var generation = fixture.pdf
        generation.generationOverrides[4] = 1
        assertReject(fixture, .xrefMismatch, bytes: generation.bytes)
        var free = fixture.pdf
        free.freeObjects = [4]
        assertReject(fixture, .xrefMismatch, bytes: free.bytes)
        var size = fixture.pdf
        size.sizeOverride = 5
        assertReject(fixture, .xrefMismatch, bytes: size.bytes)
        let badZero = T020Fixture.replacing(fixture.pdf.bytes, "0000000000 65535 f \n", "0000000001 65535 f \n")
        assertReject(fixture, .xrefMismatch, bytes: badZero)
    }

    func testDuplicateXrefSubsectionsObjectDefinitionsAndOffsetsRefuse() throws {
        let fixture = try T020Fixture.make()
        var duplicateXref = fixture.pdf
        duplicateXref.extraXref = Data("1 1\n0000000009 00000 n \n".utf8)
        assertReject(fixture, .xrefMismatch, bytes: duplicateXref.bytes)
        var duplicateObject = fixture.pdf
        duplicateObject.objectNumberOverrides[5] = 4
        assertReject(fixture, .xrefMismatch, bytes: duplicateObject.bytes)
        var sharedOffset = fixture.pdf
        sharedOffset.offsetOverrides[4] = 9
        assertReject(fixture, .xrefMismatch, bytes: sharedOffset.bytes)
    }

    func testIncrementalHistoryPrevXrefStreamsAndMultipleRootsRefuse() throws {
        let fixture = try T020Fixture.make()
        for entry in ["/Prev 9", "/XRefStm 9", "/Root 1 0 R", "/Info 4 0 R",
                      "/Encrypt 4 0 R", "/ID [<0102> <0304>]"] {
            var pdf = fixture.pdf
            pdf.trailerExtra = entry
            assertReject(fixture, .unsupportedStructure, bytes: pdf.bytes)
        }
        var incremental = fixture.pdf
        incremental.afterEOF = Data("1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\nxref\n1 1\n0000000009 00000 n \ntrailer\n<< /Size 6 /Root 1 0 R /Prev 9 >>\nstartxref\n9\n%%EOF\n".utf8)
        assertReject(fixture, .unaccountedBytes, bytes: incremental.bytes)
        var objectStream = fixture.pdf
        objectStream.objects[3] = T020Fixture.stream("/Type /ObjStm /N 1 /First 4", Data("1 0 <<>>".utf8))
        assertReject(fixture, .unsupportedStructure, bytes: objectStream.bytes)
        var xrefStream = fixture.pdf
        xrefStream.objects[3] = T020Fixture.stream("/Type /XRef /W [1 2 1]", Data([0, 0, 0, 0]))
        assertReject(fixture, .unsupportedStructure, bytes: xrefStream.bytes)
    }

    func testCyclesDanglingReferencesPageReuseAndSharedImagesRefuse() throws {
        let fixture = try T020Fixture.make()
        for (id, body) in [(1, "<< /Type /Catalog /Pages 1 0 R >>"),
                           (2, "<< /Type /Pages /Kids [2 0 R] /Count 1 >>"),
                           (2, "<< /Type /Pages /Kids [99 0 R] /Count 1 >>")] {
            var pdf = fixture.pdf
            pdf.objects[id - 1] = Data(body.utf8)
            assertReject(fixture, .unsupportedStructure, bytes: pdf.bytes)
        }
        let multi = try T020Fixture.make(pages: [.pattern(), .pattern(seed: 1)])
        var reused = multi.pdf
        reused.objects[1] = Data("<< /Type /Pages /Kids [3 0 R 3 0 R] /Count 2 >>".utf8)
        assertReject(multi, .unsupportedStructure, bytes: reused.bytes)
        let shared = multi.pdf.replacingPageResources("<< /XObject << /Im0 4 0 R >> >>", page: 1)
        assertReject(multi, .unsupportedStructure, bytes: shared.bytes)
        let parent = fixture.pdf.replacingPageToken("/Parent 2 0 R", with: "/Parent 3 0 R")
        assertReject(fixture, .unsupportedStructure, bytes: parent.bytes)
    }

    func testEveryPageMustMatchCompleteManifestCountAndOrder() throws {
        let multi = try T020Fixture.make(pages: [.pattern(seed: 1), .pattern(seed: 2)])
        var missing = multi
        missing.manifest.pages.removeLast()
        assertReject(missing, .pageCountMismatch)
        var reversed = multi
        reversed.manifest.pages.reverse()
        assertReject(reversed, .pixelHashMismatch)
        var changedCount = multi.pdf
        changedCount.objects[1] = Data("<< /Type /Pages /Kids [3 0 R 6 0 R] /Count 1 >>".utf8)
        assertReject(multi, .invalidPDF, bytes: changedCount.bytes)
    }

    func testPageGeometryRotationCropAndUserUnitCannotHidePixels() throws {
        let fixture = try T020Fixture.make()
        for replacement in ["[0 0 6 3]", "[1 0 6 3]", "[0 0 5 0]", "[0 0 -5 3]"] {
            let pdf = fixture.pdf.replacingPageToken("/MediaBox [0 0 5 3]", with: "/MediaBox \(replacement)")
            assertReject(fixture, .geometryMismatch, bytes: pdf.bytes)
        }
        for entry in ["/Rotate 90", "/CropBox [0 0 4 3]", "/UserUnit 2",
                      "/BleedBox [0 0 5 3]", "/TrimBox [0 0 5 3]"] {
            assertReject(fixture, .unsupportedStructure, bytes: fixture.pdf.addingPageEntry(entry).bytes)
        }
    }

    func testRasterDimensionsMustMatchEvenWhenBytesAndHashAgree() throws {
        let fixture = try T020Fixture.make()
        let transposed = fixture.pdf.replacingImageToken("/Width 5 /Height 3", with: "/Width 3 /Height 5")
        assertReject(fixture, .geometryMismatch, bytes: transposed.bytes)
        var badOracle = fixture
        badOracle.manifest.pages[0].sanitizedPNG = try T020ImageIO.png(rgb: fixture.pages[0].rgb, width: 3, height: 5)
        assertReject(badOracle, .geometryMismatch)
    }

    func testByteTamperAndIncorrectDeclaredPixelHashRefuse() throws {
        let fixture = try T020Fixture.make()
        var page = fixture.pages[0]
        page.rgb[0] ^= 255
        var changedPDF = fixture.pdf
        changedPDF.objects[3] = T020Fixture.stream(T020Fixture.imageDictionary(width: "5", height: "3"), Data(page.rgb))
        assertReject(fixture, .pixelHashMismatch, bytes: changedPDF.bytes)
        var changedHash = fixture
        changedHash.manifest.pages[0].sanitizedPixelSHA256 = Data(repeating: 0xa5, count: 32)
        assertReject(changedHash, .pixelHashMismatch)
    }

    func testOraclePixelTamperRefusesEvenWithMatchingTamperedOracleHash() throws {
        let fixture = try T020Fixture.make()
        var page = fixture.pages[0]
        page.rgb[3] ^= 255
        var changed = fixture
        changed.manifest.pages[0] = try T020Fixture.expectation(page, id: fixture.manifest.pages[0].pageID)
        // Hash agrees with independent oracle; output pixels disagree.
        assertReject(changed, .pixelHashMismatch)
    }

    func testMaskMismatchCannotBeHiddenByAgreementOfPDFOracleAndHash() throws {
        var page = T020Fixture.Page.pattern(width: 6, height: 4)
        page.masks = [.init(x: 1, y: 1, width: 3, height: 2, fill: .init(red: 0, green: 0, blue: 0))]
        // Deliberately do NOT apply the mask. Both actual bytes and oracle agree.
        let fixture = try T020Fixture.make(pages: [page])
        XCTAssertEqual(T020Fixture.hash(Data(page.rgb)), fixture.manifest.pages[0].sanitizedPixelSHA256)
        assertReject(fixture, .maskMismatch)
    }

    func testOneWrongMaskChannelAndBoundaryPixelAreDetectedWithAgreeingHashes() throws {
        for (x, y, channel) in [(1, 1, 0), (3, 2, 2)] {
            var page = T020Fixture.Page.pattern(width: 6, height: 4)
            page.masks = [.init(x: 1, y: 1, width: 3, height: 2, fill: .init(red: 0, green: 0, blue: 0))]
            page.applyMasks()
            page.rgb[(y * page.width + x) * 3 + channel] = 1
            assertReject(try T020Fixture.make(pages: [page]), .maskMismatch)
        }
    }

    func testMaskBoundsAreHalfOpenFiniteIntegerRangesWithoutOverflow() throws {
        let fixture = try T020Fixture.make()
        for bounds in [(-1, 0, 1, 1), (0, -1, 1, 1), (0, 0, 0, 1), (0, 0, 1, -1),
                       (4, 0, 2, 1), (0, 2, 1, 2), (Int.max, 0, 1, 1),
                       (1, 1, Int.max, Int.max)] {
            var changed = fixture
            changed.manifest.pages[0].masks = [.init(x: bounds.0, y: bounds.1, width: bounds.2, height: bounds.3,
                                                   fill: .init(red: 0, green: 0, blue: 0))]
            assertReject(changed, .invalidManifest)
        }
    }

    func testConflictingOverlappingMasksAreInvalidRatherThanOrderDependent() throws {
        var fixture = try T020Fixture.make()
        fixture.manifest.pages[0].masks = [
            .init(x: 0, y: 0, width: 2, height: 2, fill: .init(red: 0, green: 0, blue: 0)),
            .init(x: 1, y: 1, width: 2, height: 2, fill: .init(red: 255, green: 255, blue: 255))]
        assertReject(fixture, .invalidManifest)
    }

    func testAllowedOperatorSequenceWithWrongPlacementFailsActualRenderComparison() throws {
        let fixture = try T020Fixture.make()
        for matrix in ["5 0 0 3 1 0", "4 0 0 3 0 0", "5 0 0 2 0 1", "-5 0 0 3 5 0"] {
            // Coverage-gate control: production refuses before its page draws.
            // These independent native helpers establish the visible difference.
            // Valid six-scalar grammar; image/oracle/hash are all unchanged.
            let pdf = fixture.pdf.withContent("q\n\(matrix) cm\n/Im0 Do\nQ\n")
            let actual = try T020ImageIO.renderCG(pdf.bytes, width: 5, height: 3)
            XCTAssertNotEqual(actual, fixture.pages[0].rgb, "The negative control must visibly differ")
            XCTAssertNotEqual(try T020ImageIO.renderPDFKit(pdf.bytes, width: 5, height: 3), fixture.pages[0].rgb)
            assertReject(fixture, .renderMismatch, bytes: pdf.bytes)
        }
    }

    func testSecondPageRenderIsCheckedEvenWhenFirstPageAndAllImageHashesMatch() throws {
        // Historical selector retained: page two fails structural coverage;
        // the independent helpers below do not witness production page draws.
        let fixture = try T020Fixture.make(pages: [.pattern(), .pattern(seed: 1)])
        let pdf = fixture.pdf.withContent("q\n5 0 0 3 1 0 cm\n/Im0 Do\nQ\n", page: 1)
        XCTAssertNotEqual(try T020ImageIO.renderCG(pdf.bytes, width: 5, height: 3, pageIndex: 1), fixture.pages[1].rgb)
        XCTAssertNotEqual(try T020ImageIO.renderPDFKit(pdf.bytes, width: 5, height: 3, pageIndex: 1), fixture.pages[1].rgb)
        assertReject(fixture, .renderMismatch, bytes: pdf.bytes)
    }

    func testFullImageCoverageIsRequiredEvenWhenUnusedPixelsWouldRenderIdentically() throws {
        var page = T020Fixture.Page.pattern()
        page.rgb = [UInt8](repeating: 255, count: page.width * page.height * 3)
        let fixture = try T020Fixture.make(pages: [page])
        let pdf = fixture.pdf.withContent("q\n5 0 0 3 1 0 cm\n/Im0 Do\nQ\n")
        // White pixels clipped on the right and a white gap on the left would
        // pass a render-only check. Whole-image coverage is independently required.
        XCTAssertEqual(try T020ImageIO.renderCG(pdf.bytes, width: 5, height: 3), page.rgb)
        assertReject(fixture, .renderMismatch, bytes: pdf.bytes)
    }

    func testImageRowFlipWithUnchangedOracleFailsHashAndDoesNotPassOnSolidFill() throws {
        let fixture = try T020Fixture.make()
        var page = fixture.pages[0]
        let stride = page.width * 3
        page.rgb = (0..<page.height).reversed().flatMap { y in Array(page.rgb[(y * stride)..<((y + 1) * stride)]) }
        XCTAssertNotEqual(page.rgb, fixture.pages[0].rgb)
        var pdf = fixture.pdf
        pdf.objects[3] = T020Fixture.stream(T020Fixture.imageDictionary(width: "5", height: "3"), Data(page.rgb))
        assertReject(fixture, .pixelHashMismatch, bytes: pdf.bytes)
    }

    func testInvalidTruncatedAndNonPNGOraclesRefuse() throws {
        let fixture = try T020Fixture.make()
        for bytes in [Data(), Data("PNG".utf8), Data(fixture.manifest.pages[0].sanitizedPNG.dropLast(12)),
                      Data("GIF89a".utf8)] {
            var changed = fixture
            changed.manifest.pages[0].sanitizedPNG = bytes
            assertReject(changed, .imageDecodeFailed)
        }
    }

    func testAlphaOracleCannotAttestOpaqueRGBEvenIfItLooksTheSame() throws {
        let fixture = try T020Fixture.make()
        var changed = fixture
        changed.manifest.pages[0].sanitizedPNG = try T020ImageIO.alphaPNG(width: 5, height: 3)
        assertReject(changed, .imageDecodeFailed)
    }

    func testPNGDimensionAndDecompressionCapsPrecedeImageIODecode() throws {
        let fixture = try T020Fixture.make()
        for dimensions in [(UInt32(8_193), UInt32(3)), (UInt32(8_192), UInt32(8_192)), (UInt32.max, UInt32.max)] {
            var changed = fixture
            // Valid IHDR CRC, tiny original IDAT: force header admission BEFORE
            // allocating/decompressing. No giant fixture allocation is performed.
            changed.manifest.pages[0].sanitizedPNG = T020ImageIO.replacingDimensions(
                fixture.manifest.pages[0].sanitizedPNG, width: dimensions.0, height: dimensions.1)
            assertReject(changed, .resourceLimit)
        }
    }

    func testResourceCapsApplyBeforeLargeDecodeOrAllocation() throws {
        let fixture = try T020Fixture.make()
        let bounds: [(WritableKeyPath<RuntimeRasterLimits, Int>, Int)] = [
            (\.maximumPDFBytes, fixture.pdf.bytes.count - 1), (\.maximumObjects, 4),
            (\.maximumDimension, 4), (\.maximumPixelsPerPage, 14), (\.maximumTotalPixels, 14),
            (\.maximumStreamBytes, 44), (\.maximumPNGBytesPerPage, fixture.manifest.pages[0].sanitizedPNG.count - 1),
            (\.maximumTotalPNGBytes, fixture.manifest.pages[0].sanitizedPNG.count - 1),
            (\.maximumDecodedBytesPerPage, 59), (\.maximumContentBytes, 4),
            (\.maximumTokenBytes, 2), (\.maximumNestingDepth, 1), (\.maximumPointExtent, 4)]
        for (key, value) in bounds {
            var limits = RuntimeRasterLimits()
            limits[keyPath: key] = value
            assertReject(fixture, .resourceLimit, limits: limits)
        }
        let multi = try T020Fixture.make(pages: [.pattern(), .pattern(seed: 1)])
        var limits = RuntimeRasterLimits()
        limits.maximumPages = 1
        assertReject(multi, .resourceLimit, limits: limits)
        limits = RuntimeRasterLimits()
        limits.maximumTotalPixels = 29 // Each page fits 15 independently.
        assertReject(multi, .resourceLimit, limits: limits)
        var masked = fixture
        masked.manifest.pages[0].masks = Array(repeating: .init(x: 0, y: 0, width: 1, height: 1,
            fill: .init(red: 0, green: 0, blue: 0)), count: 2)
        limits = RuntimeRasterLimits()
        limits.maximumMasksPerPage = 1
        assertReject(masked, .resourceLimit, limits: limits)
    }

    func testResourceBoundaryEqualityIsAccepted() throws {
        let fixture = try T020Fixture.make()
        var limits = RuntimeRasterLimits()
        limits.maximumPDFBytes = fixture.pdf.bytes.count
        limits.maximumPages = 1
        limits.maximumObjects = 5
        limits.maximumDimension = 5
        limits.maximumPixelsPerPage = 15
        limits.maximumTotalPixels = 15
        limits.maximumStreamBytes = 45
        limits.maximumPNGBytesPerPage = fixture.manifest.pages[0].sanitizedPNG.count
        limits.maximumTotalPNGBytes = fixture.manifest.pages[0].sanitizedPNG.count
        limits.maximumPointExtent = 5
        try assertAccept(fixture, limits: limits)
    }

    func testInvalidOrRaisedResourceCapsRefuseRatherThanDisableLimits() throws {
        let fixture = try T020Fixture.make()
        let keys: [WritableKeyPath<RuntimeRasterLimits, Int>] = [
            \.maximumPDFBytes, \.maximumPages, \.maximumObjects, \.maximumDimension,
            \.maximumPixelsPerPage, \.maximumTotalPixels, \.maximumStreamBytes,
            \.maximumPNGBytesPerPage, \.maximumTotalPNGBytes, \.maximumDecodedBytesPerPage,
            \.maximumContentBytes, \.maximumTokenBytes, \.maximumNestingDepth,
            \.maximumMasksPerPage, \.maximumPointExtent]
        for key in keys {
            for value in [0, -1, Int.max] {
                var limits = RuntimeRasterLimits()
                limits[keyPath: key] = value
                assertReject(fixture, .invalidLimits, limits: limits)
            }
        }
    }

    func testOversizedDeclaredStreamAndDeepNestingAreBoundedWithoutPayloadAllocation() throws {
        let fixture = try T020Fixture.make()
        var pdf = fixture.pdf
        pdf.objects[3] = T020Fixture.stream(T020Fixture.imageDictionary(width: "5", height: "3"),
                                           Data(), length: "24000001")
        assertReject(fixture, .resourceLimit, bytes: pdf.bytes)
        pdf = fixture.pdf
        pdf.objects[0] = Data(("<< /Type /Catalog /Pages " + String(repeating: "[", count: 9) +
            "2 0 R" + String(repeating: "]", count: 9) + " >>").utf8)
        assertReject(fixture, .resourceLimit, bytes: pdf.bytes)
        let longNumber = fixture.pdf.replacingImageToken("/Width 5", with: "/Width " + String(repeating: "9", count: 33))
        assertReject(fixture, .resourceLimit, bytes: longNumber.bytes)
    }

    func testXrefCountAndOffsetArithmeticIsBoundedWithoutTrustingTrailerSize() throws {
        let fixture = try T020Fixture.make()
        var pdf = fixture.pdf
        pdf.xrefCountOverride = "9223372036854775807"
        assertReject(fixture, .resourceLimit, bytes: pdf.bytes)
        pdf = fixture.pdf
        pdf.startXrefTokenOverride = "9223372036854775807"
        assertReject(fixture, .xrefMismatch, bytes: pdf.bytes)
        pdf = fixture.pdf
        pdf.sizeOverride = Int.max
        assertReject(fixture, .resourceLimit, bytes: pdf.bytes)
        pdf = fixture.pdf
        pdf.startXrefTokenOverride = "-1"
        assertReject(fixture, .xrefMismatch, bytes: pdf.bytes)
    }

    func testCancellationAtEntryPropagatesExactCallerError() throws {
        let fixture = try T020Fixture.make()
        var calls = 0
        XCTAssertThrowsError(try RuntimeOutputVerifier.verify(fixture.pdf.bytes, manifest: fixture.manifest,
            expectedBinding: fixture.manifest.binding, safePoint: {
                calls += 1
                throw T020Fixture.Stop.requested
            })) {
            XCTAssertEqual($0 as? T020Fixture.Stop, .requested)
        }
        XCTAssertEqual(calls, 1)
    }

    func testCancellationIsCheckedAgainDuringOtherwiseValidWork() throws {
        let fixture = try T020Fixture.make(pages: [.pattern(), .pattern(seed: 1)])
        var calls = 0
        XCTAssertThrowsError(try RuntimeOutputVerifier.verify(fixture.pdf.bytes, manifest: fixture.manifest,
            expectedBinding: fixture.manifest.binding, safePoint: {
                calls += 1
                if calls == 2 { throw T020Fixture.Stop.requested }
            })) {
            XCTAssertEqual($0 as? T020Fixture.Stop, .requested)
        }
        XCTAssertEqual(calls, 2)
    }

    func testSuccessfulTraversalHasBoundedScanAndPerPageSafePoints() throws {
        let fixture = try T020Fixture.make(pages: [.pattern(width: 160, height: 120), .pattern(seed: 2)])
        var calls = 0
        _ = try RuntimeOutputVerifier.verify(fixture.pdf.bytes, manifest: fixture.manifest,
            expectedBinding: fixture.manifest.binding, safePoint: { calls += 1 })
        XCTAssertGreaterThanOrEqual(calls, 12, "Entry plus checks around decode/render and between pages")
        XCTAssertLessThan(calls, fixture.pdf.bytes.count, "Do not introduce one callback per byte")
    }

    func testCancellationAtMiddleAndFinalObservedCheckpointsPreventsEvidenceReturn() throws {
        let fixture = try T020Fixture.make(pages: [.pattern(width: 160, height: 120), .pattern(seed: 3)])
        var total = 0
        _ = try RuntimeOutputVerifier.verify(fixture.pdf.bytes, manifest: fixture.manifest,
            expectedBinding: fixture.manifest.binding, safePoint: { total += 1 })
        XCTAssertGreaterThanOrEqual(total, 12)
        for target in Set([1, 2, max(3, total / 2), total]).sorted() {
            var calls = 0
            XCTAssertThrowsError(try RuntimeOutputVerifier.verify(fixture.pdf.bytes, manifest: fixture.manifest,
                expectedBinding: fixture.manifest.binding, safePoint: {
                    calls += 1
                    if calls == target { throw T020Fixture.Stop.requested }
                })) {
                XCTAssertEqual($0 as? T020Fixture.Stop, .requested)
            }
            XCTAssertEqual(calls, target)
        }
    }

    private func assertAccept(_ fixture: T020Fixture.Case, limits: RuntimeRasterLimits = .hardMaximum,
                              file: StaticString = #filePath, line: UInt = #line) throws {
        let bytes = fixture.pdf.bytes
        let result = try RuntimeOutputVerifier.verify(bytes, manifest: fixture.manifest,
            expectedBinding: fixture.manifest.binding, limits: limits, safePoint: {})
        XCTAssertEqual(result.binding, fixture.manifest.binding, file: file, line: line)
        XCTAssertEqual(result.pdfSHA256, T020Fixture.hash(bytes), file: file, line: line)
        XCTAssertEqual(result.byteCount, bytes.count, file: file, line: line)
        XCTAssertEqual(result.accountedByteCount, bytes.count, file: file, line: line)
        XCTAssertEqual(result.objectCount, 2 + 3 * fixture.manifest.pages.count, file: file, line: line)
        XCTAssertEqual(result.pages.count, fixture.manifest.pages.count, file: file, line: line)
        for (actual, expected) in zip(result.pages, fixture.manifest.pages) {
            XCTAssertEqual(actual.pageID, expected.pageID, file: file, line: line)
            XCTAssertEqual(actual.geometry, expected.geometry, file: file, line: line)
            XCTAssertEqual(actual.pixelWidth, expected.pixelWidth, file: file, line: line)
            XCTAssertEqual(actual.pixelHeight, expected.pixelHeight, file: file, line: line)
            XCTAssertEqual(actual.decodedPixelSHA256, expected.sanitizedPixelSHA256, file: file, line: line)
            XCTAssertEqual(actual.coreGraphicsRenderSHA256, expected.sanitizedPixelSHA256, file: file, line: line)
            XCTAssertEqual(actual.pdfKitRenderSHA256, expected.sanitizedPixelSHA256, file: file, line: line)
        }
    }

    private func assertReject(_ fixture: T020Fixture.Case, _ expected: RuntimeRasterVerificationError,
                              bytes: Data? = nil, expectedBinding: RuntimeRasterBinding? = nil,
                              limits: RuntimeRasterLimits = .hardMaximum,
                              file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try RuntimeOutputVerifier.verify(bytes ?? fixture.pdf.bytes, manifest: fixture.manifest,
            expectedBinding: expectedBinding ?? fixture.manifest.binding, limits: limits, safePoint: {}),
            file: file, line: line) { error in
                XCTAssertEqual(error as? RuntimeRasterVerificationError, expected, file: file, line: line)
            }
    }
}

// MARK: - Independent synthetic wire fixtures (test target only)

/// Handwritten PDF objects and classic xref offsets. Does not call the verifier,
/// PDFium, qpdf, a future redaction producer, or a native PDF writer.
nonisolated private enum T020Fixture {
    enum Stop: Error, Equatable { case requested }
    enum FixtureError: Error { case oracleMismatch }

    struct Case {
        var pdf: PDF
        var manifest: RuntimeRasterManifest
        var pages: [Page]
    }

    struct Page {
        var width: Int
        var height: Int
        var geometry: RuntimeRasterGeometry
        var rgb: [UInt8]
        var masks: [RuntimeRasterMask]

        static func pattern(width: Int = 5, height: Int = 3, seed: Int = 0) -> Page {
            // Asymmetric rows/columns expose ordering, flips, crop and stretch.
            let colors: [[UInt8]] = [[255, 0, 0], [0, 255, 0], [0, 0, 255], [255, 255, 0],
                                     [0, 255, 255], [255, 0, 255], [255, 255, 255], [0, 0, 0]]
            let pixels = (0..<height).flatMap { y in
                (0..<width).flatMap { x in colors[(x + 3 * y + seed) % colors.count] }
            }
            return Page(width: width, height: height,
                geometry: .init(widthPoints: Double(width), heightPoints: Double(height)),
                rgb: pixels, masks: [])
        }

        mutating func applyMasks() {
            for mask in masks {
                for y in mask.y..<(mask.y + mask.height) {
                    for x in mask.x..<(mask.x + mask.width) {
                        let index = (y * width + x) * 3
                        rgb[index] = mask.fill.red
                        rgb[index + 1] = mask.fill.green
                        rgb[index + 2] = mask.fill.blue
                    }
                }
            }
        }
    }

    struct PDF {
        var objects: [Data]
        var header = Data("%PDF-1.4\n".utf8)
        var gapBeforeXref = Data()
        var afterEOF = Data()
        var extraXref = Data()
        var trailerExtra = ""
        var offsetOverrides: [Int: Int] = [:]
        var generationOverrides: [Int: Int] = [:]
        var objectNumberOverrides: [Int: Int] = [:]
        var freeObjects: Set<Int> = []
        var startXrefAdjustment = 0
        var startXrefTokenOverride: String?
        var xrefCountOverride: String?
        var sizeOverride: Int?

        var bytes: Data {
            var result = header
            var offsets = [0]
            for (index, body) in objects.enumerated() {
                let id = index + 1
                offsets.append(result.count)
                result.append(Data("\(objectNumberOverrides[id] ?? id) 0 obj\n".utf8))
                result.append(body)
                result.append(Data("\nendobj\n".utf8))
            }
            result.append(gapBeforeXref)
            let xrefOffset = result.count
            result.append(Data("xref\n0 \(xrefCountOverride ?? String(offsets.count))\n0000000000 65535 f \n".utf8))
            for id in 1..<offsets.count {
                let offset = Self.pad(offsetOverrides[id] ?? offsets[id], digits: 10)
                let generation = Self.pad(generationOverrides[id] ?? 0, digits: 5)
                result.append(Data("\(offset) \(generation) \(freeObjects.contains(id) ? "f" : "n") \n".utf8))
            }
            result.append(extraXref)
            let extra = trailerExtra.isEmpty ? "" : " " + trailerExtra
            let start = startXrefTokenOverride ?? String(xrefOffset + startXrefAdjustment)
            result.append(Data("trailer\n<< /Size \(sizeOverride ?? offsets.count) /Root 1 0 R\(extra) >>\nstartxref\n\(start)\n%%EOF\n".utf8))
            result.append(afterEOF)
            return result
        }

        func addingPageEntry(_ entry: String, page: Int = 0) -> PDF {
            var copy = self
            let index = 2 + 3 * page
            let body = String(decoding: copy.objects[index], as: UTF8.self)
            precondition(body.hasSuffix(" >>"))
            copy.objects[index] = Data((String(body.dropLast(3)) + " " + entry + " >>").utf8)
            return copy
        }

        func replacingPageResources(_ resources: String, page: Int = 0) -> PDF {
            let image = 4 + 3 * page
            return replacingPageToken("/Resources << /XObject << /Im0 \(image) 0 R >> >>",
                with: "/Resources \(resources)", page: page)
        }

        func replacingPageToken(_ old: String, with new: String, page: Int = 0) -> PDF {
            var copy = self
            let index = 2 + 3 * page
            copy.objects[index] = T020Fixture.replacing(copy.objects[index], old, new)
            return copy
        }

        func addingImageEntry(_ entry: String, page: Int = 0) -> PDF {
            replacingImageToken(" >>\nstream\n", with: " \(entry) >>\nstream\n", page: page)
        }

        func replacingImageToken(_ old: String, with new: String, page: Int = 0) -> PDF {
            var copy = self
            let index = 3 + 3 * page
            copy.objects[index] = T020Fixture.replacing(copy.objects[index], old, new)
            return copy
        }

        func withContent(_ content: String, page: Int = 0, extra: String = "") -> PDF {
            var copy = self
            copy.objects[4 + 3 * page] = T020Fixture.stream(extra, Data(content.utf8))
            return copy
        }

        private static func pad(_ value: Int, digits: Int) -> String {
            let token = String(value)
            precondition(value >= 0 && token.count <= digits)
            return String(repeating: "0", count: digits - token.count) + token
        }
    }

    static func make(pages: [Page] = [.pattern()]) throws -> Case {
        let kids = pages.indices.map { "\(3 + 3 * $0) 0 R" }.joined(separator: " ")
        var objects = [Data("<< /Type /Catalog /Pages 2 0 R >>".utf8),
                       Data("<< /Type /Pages /Kids [\(kids)] /Count \(pages.count) >>".utf8)]
        var expectations: [RuntimeRasterPageExpectation] = []
        for (index, page) in pages.enumerated() {
            let imageID = 4 + 3 * index
            let contentID = 5 + 3 * index
            let width = number(page.geometry.widthPoints)
            let height = number(page.geometry.heightPoints)
            objects.append(Data("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(width) \(height)] /Resources << /XObject << /Im0 \(imageID) 0 R >> >> /Contents \(contentID) 0 R >>".utf8))
            objects.append(stream(imageDictionary(width: String(page.width), height: String(page.height)), Data(page.rgb)))
            objects.append(stream("", Data(content(width: width, height: height).utf8)))
            expectations.append(try expectation(page, id: UUID()))
        }
        let binding = RuntimeRasterBinding(operationID: UUID(), baseRevisionID: UUID(), baseSHA256: hash(Data("SYNTHETIC_BASE_ONLY".utf8)))
        return Case(pdf: PDF(objects: objects), manifest: .init(binding: binding, pages: expectations), pages: pages)
    }

    static func expectation(_ page: Page, id: UUID) throws -> RuntimeRasterPageExpectation {
        let png = try T020ImageIO.png(rgb: page.rgb, width: page.width, height: page.height)
        let decoded = try T020ImageIO.decode(png)
        guard decoded.width == page.width, decoded.height == page.height, decoded.rgb == page.rgb else {
            throw FixtureError.oracleMismatch
        }
        return .init(pageID: id, geometry: page.geometry, pixelWidth: page.width, pixelHeight: page.height,
            sanitizedPNG: png, sanitizedPixelSHA256: hash(Data(decoded.rgb)), masks: page.masks)
    }

    static func imageDictionary(width: String, height: String) -> String {
        "/Type /XObject /Subtype /Image /Width \(width) /Height \(height) /ColorSpace /DeviceRGB /BitsPerComponent 8"
    }

    static func stream(_ dictionary: String, _ payload: Data, length: String? = nil) -> Data {
        let keys = dictionary.isEmpty ? "" : " " + dictionary
        var data = Data("<<\(keys) /Length \(length ?? String(payload.count)) >>\nstream\n".utf8)
        data.append(payload)
        data.append(Data("\nendstream".utf8))
        return data
    }

    static func content(width: String, height: String) -> String {
        "q\n\(width) 0 0 \(height) 0 0 cm\n/Im0 Do\nQ\n"
    }

    static func number(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(value)
    }

    static func hash(_ bytes: Data) -> Data { Data(SHA256.hash(data: bytes)) }

    static func replacing(_ bytes: Data, _ old: String, _ new: String) -> Data {
        guard let range = bytes.range(of: Data(old.utf8)) else {
            preconditionFailure("Synthetic fixture template drift")
        }
        var copy = bytes
        copy.replaceSubrange(range, with: new.utf8)
        return copy
    }
}

/// Test-only independent PNG/pixel and native render oracle. No PDF serialization.
/// Its fixed corner-color control must pass before interpreting verifier RED.
nonisolated private enum T020ImageIO {
    enum Failure: Error { case image, decode, context, document, nonOpaque }
    struct Pixels { var width: Int; var height: Int; var rgb: [UInt8] }

    static func png(rgb: [UInt8], width: Int, height: Int) throws -> Data {
        precondition(rgb.count == width * height * 3)
        guard let provider = CGDataProvider(data: Data(rgb) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 24,
                bytesPerRow: width * 3, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider,
                decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { throw Failure.image }
        return try encode(image)
    }

    static func alphaPNG(width: Int, height: Int) throws -> Data {
        let rgba = [UInt8](repeating: 127, count: width * height * 4)
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: provider,
                decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { throw Failure.image }
        return try encode(image)
    }

    private static func encode(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else {
            throw Failure.image
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw Failure.image }
        return data as Data
    }

    static func decode(_ png: Data) throws -> Pixels {
        guard let source = CGImageSourceCreateWithData(png as CFData,
            [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) == 1,
              let image = CGImageSourceCreateImageAtIndex(source, 0,
                [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { throw Failure.decode }
        let rgb = try bitmap(width: image.width, height: image.height) { context in
            context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height)))
        }
        return Pixels(width: image.width, height: image.height, rgb: rgb)
    }

    static func renderCG(_ pdf: Data, width: Int, height: Int, pageIndex: Int = 0) throws -> [UInt8] {
        guard let provider = CGDataProvider(data: pdf as CFData), let document = CGPDFDocument(provider),
              let page = document.page(at: pageIndex + 1) else { throw Failure.document }
        let box = page.getBoxRect(.mediaBox)
        return try bitmap(width: width, height: height) { context in
            context.scaleBy(x: CGFloat(width) / box.width, y: CGFloat(height) / box.height)
            context.drawPDFPage(page)
        }
    }

    static func renderPDFKit(_ pdf: Data, width: Int, height: Int, pageIndex: Int = 0) throws -> [UInt8] {
        guard let document = PDFDocument(data: pdf), let page = document.page(at: pageIndex) else { throw Failure.document }
        let box = page.bounds(for: .mediaBox)
        return try bitmap(width: width, height: height) { context in
            context.scaleBy(x: CGFloat(width) / box.width, y: CGFloat(height) / box.height)
            page.draw(with: .mediaBox, to: context)
        }
    }

    private static func bitmap(width: Int, height: Int, paint: (CGContext) -> Void) throws -> [UInt8] {
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        try rgba.withUnsafeMutableBytes { storage in
            guard let context = CGContext(data: storage.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else {
                throw Failure.context
            }
            context.setShouldAntialias(false)
            context.setAllowsAntialiasing(false)
            context.interpolationQuality = .none
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
            paint(context)
            context.flush()
        }
        var rgb: [UInt8] = []
        rgb.reserveCapacity(width * height * 3)
        for index in stride(from: 0, to: rgba.count, by: 4) {
            guard rgba[index + 3] == 255 else { throw Failure.nonOpaque }
            rgb.append(contentsOf: rgba[index..<(index + 3)])
        }
        return rgb
    }

    static func replacingDimensions(_ png: Data, width: UInt32, height: UInt32) -> Data {
        var copy = png
        precondition(copy.count >= 33 && String(decoding: copy[12..<16], as: UTF8.self) == "IHDR")
        func bigEndian(_ value: UInt32) -> [UInt8] {
            [UInt8(truncatingIfNeeded: value >> 24), UInt8(truncatingIfNeeded: value >> 16),
             UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)]
        }
        copy.replaceSubrange(16..<24, with: bigEndian(width) + bigEndian(height))
        var crc = UInt32.max
        for byte in copy[12..<29] {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ ((crc & 1) == 1 ? 0xedb88320 : 0) }
        }
        copy.replaceSubrange(29..<33, with: bigEndian(crc ^ UInt32.max))
        return copy
    }
}

#if DEBUG
// MARK: - T020 review remediation: same tests for behavioral RED and GREEN

extension RuntimeOutputVerifierTests {
    func testReviewNativeStagesReachRealWorkOnEveryPageAndHooksStayPerCall() throws {
        let fixture = try T020Fixture.make(pages: [.pattern(width: 7, height: 3), .pattern(width: 2, height: 9, seed: 2)])
        try assertAccept(fixture) // All existing exact receipt assertions, ordinary entry point.
        let plain = try RuntimeOutputVerifier.verify(fixture.pdf.bytes, manifest: fixture.manifest,
            expectedBinding: fixture.manifest.binding, safePoint: {})
        var events: [T020ReviewEvent] = []
        let qualified = try RuntimeOutputVerifier.verify(fixture.pdf.bytes, manifest: fixture.manifest,
            expectedBinding: fixture.manifest.binding, safePoint: {}, observe: { stage, page in
                if events.count < 32 { events.append(.init(stage: stage, page: page)) }
            }, perturb: { _, _ in false })
        XCTAssertEqual(qualified, plain, "Qualification uses the ordinary verified receipts")
        XCTAssertEqual(events, reviewTrace(pageCount: 2))
        // The next public call cannot inherit either callback from this call.
        let next = try RuntimeOutputVerifier.verify(fixture.pdf.bytes, manifest: fixture.manifest,
            expectedBinding: fixture.manifest.binding, safePoint: {})
        XCTAssertEqual(next, plain)
        XCTAssertEqual(events, reviewTrace(pageCount: 2))
    }

    func testReviewPNGDecodedChannelPerturbationFailsPixelHashAfterNativeWork() throws {
        try reviewPerturbation(.pngDecode, page: 0, failure: .pixelHashMismatch)
    }

    func testReviewBMPDecodedChannelPerturbationFailsPixelHashAfterNativeWork() throws {
        try reviewPerturbation(.bmpDecode, page: 0, failure: .pixelHashMismatch)
    }

    func testReviewCoreGraphicsChannelPerturbationFailsRenderAfterNativeWork() throws {
        try reviewPerturbation(.coreGraphicsDraw, page: 0, failure: .renderMismatch)
    }

    func testReviewPDFKitChannelPerturbationFailsRenderAfterNativeWork() throws {
        try reviewPerturbation(.pdfKitDraw, page: 0, failure: .renderMismatch)
    }

    func testReviewSecondPageCoreGraphicsChannelPerturbationFailsRenderAfterNativeWork() throws {
        try reviewPerturbation(.coreGraphicsDraw, page: 1, failure: .renderMismatch)
    }

    func testReviewSecondPagePDFKitChannelPerturbationFailsRenderAfterNativeWork() throws {
        try reviewPerturbation(.pdfKitDraw, page: 1, failure: .renderMismatch)
    }

    func testReviewGeneratedPNGProfileAcceptsTinyExifForSeveralDimensions() throws {
        for (width, height) in [(2, 2), (5, 3), (2, 9), (17, 1)] {
            let fixture = try T020Fixture.make(pages: [.pattern(width: width, height: height)])
            try assertAccept(fixture) // Unchanged ImageIO-generated PNG, no normalization.
            let chunks = try T020ReviewPNG.chunks(fixture.manifest.pages[0].sanitizedPNG)
            // Pin the supplied native provenance; never accept an unexpected
            // encoder profile merely by stripping its metadata in production.
            XCTAssertEqual(chunks.map(\.type).filter { $0 != "IDAT" }, ["IHDR", "sRGB", "eXIf", "IEND"])
            XCTAssertEqual(chunks.filter { $0.type == "sRGB" }.map(\.body), [Data([0])])
            XCTAssertEqual(chunks.filter { $0.type == "eXIf" }.map(\.body),
                           [T020ReviewPNG.exif(width: width, height: height)])
            // Independent synthetic variations: no metadata, sRGB only (all four
            // defined rendering intents), tiny eXIf only, both, consecutive IDAT.
            // These are test fixture construction, never a verifier repair path.
            let exif = T020ReviewPNG.Chunk(type: "eXIf", body: T020ReviewPNG.exif(width: width, height: height))
            var variants: [[T020ReviewPNG.Chunk]] = [[], [exif]]
            for intent in UInt8(0)...UInt8(3) { variants.append([.init(type: "sRGB", body: Data([intent]))]) }
            variants.append([.init(type: "sRGB", body: Data([0])), exif])
            for metadata in variants {
                var changed = fixture
                changed.manifest.pages[0].sanitizedPNG = try T020ReviewPNG.withMetadata(
                    fixture.manifest.pages[0].sanitizedPNG, metadata)
                try assertAccept(changed)
            }
            let base = try T020ReviewPNG.pixelChunks(fixture.manifest.pages[0].sanitizedPNG)
            let idat = base.filter { $0.type == "IDAT" }.reduce(into: Data()) { $0.append($1.body) }
            XCTAssertGreaterThan(idat.count, 1)
            let midpoint = idat.count / 2
            var split = fixture
            split.manifest.pages[0].sanitizedPNG = T020ReviewPNG.assemble([
                base[0], .init(type: "IDAT", body: Data(idat.prefix(midpoint))),
                .init(type: "IDAT", body: Data(idat.dropFirst(midpoint))), base[base.count - 1]])
            try assertAccept(split)
        }
    }

    func testReviewZTXTMetadataRefusesBeforeVerifierImageIO() throws {
        let fixture = try T020Fixture.make()
        let png = try T020ReviewPNG.insertingMetadata(fixture.manifest.pages[0].sanitizedPNG,
            [.init(type: "zTXt", body: T020ReviewPNG.ztxt)])
        let independent = try T020ImageIO.decode(png)
        XCTAssertEqual(independent.rgb, fixture.pages[0].rgb, "Valid bounded metadata leaves pixels unchanged")
        XCTAssertEqual(independent.width, 5)
        XCTAssertEqual(independent.height, 3)
        try assertAccept(fixture)
        reviewMetadataRefusal(fixture, png: png)
    }

    func testReviewITXTMetadataRefusesBeforeVerifierImageIO() throws {
        let fixture = try T020Fixture.make()
        let png = try T020ReviewPNG.insertingMetadata(fixture.manifest.pages[0].sanitizedPNG,
            [.init(type: "iTXt", body: T020ReviewPNG.itxt)])
        let independent = try T020ImageIO.decode(png)
        XCTAssertEqual(independent.rgb, fixture.pages[0].rgb)
        XCTAssertEqual(independent.width, 5)
        XCTAssertEqual(independent.height, 3)
        try assertAccept(fixture)
        reviewMetadataRefusal(fixture, png: png)
    }

    func testReviewICCPMetadataRefusesBeforeVerifierImageIO() throws {
        let fixture = try T020Fixture.make()
        // No sRGB chunk conflicts with the small syntactically valid RGB ICC.
        let withoutSRGB = T020ReviewPNG.assemble(try T020ReviewPNG.chunks(
            fixture.manifest.pages[0].sanitizedPNG).filter { $0.type != "sRGB" })
        let png = try T020ReviewPNG.insertingMetadata(withoutSRGB,
            [.init(type: "iCCP", body: T020ReviewPNG.iccp)])
        let independent = try T020ImageIO.decode(png)
        XCTAssertEqual(independent.width, 5)
        XCTAssertEqual(independent.height, 3)
        XCTAssertEqual(independent.rgb.count, fixture.pages[0].rgb.count)
        try assertAccept(fixture)
        reviewMetadataRefusal(fixture, png: png)
    }

    func testReviewUnknownAncillaryMetadataRefusesBeforeVerifierImageIO() throws {
        let fixture = try T020Fixture.make()
        try assertAccept(fixture)
        for chunk in [T020ReviewPNG.Chunk(type: "vpAg", body: Data([1, 2, 3])),
                      .init(type: "tEXt", body: Data("Comment\0bounded".utf8))] {
            let png = try T020ReviewPNG.insertingMetadata(fixture.manifest.pages[0].sanitizedPNG, [chunk])
            XCTAssertEqual(try T020ImageIO.decode(png).rgb, fixture.pages[0].rgb)
            reviewMetadataRefusal(fixture, png: png)
        }
    }

    func testReviewPNGMetadataMultiplicityPlacementAndTemplateRefuseBeforeImageIO() throws {
        let fixture = try T020Fixture.make()
        try assertAccept(fixture)
        let base = try T020ReviewPNG.pixelChunks(fixture.manifest.pages[0].sanitizedPNG)
        let srgb = T020ReviewPNG.Chunk(type: "sRGB", body: Data([0]))
        let exif = T020ReviewPNG.Chunk(type: "eXIf", body: T020ReviewPNG.exif(width: 5, height: 3))
        var wrongOffset = exif.body
        wrongOffset[21] = 0x1b // TIFF sub-IFD offset differs from the generated template.
        var wrongTag = exif.body
        wrongTag[29] = 0x04 // Additional/foreign TIFF semantic, even at the same length.
        let metadata: [[T020ReviewPNG.Chunk]] = [
            [srgb, srgb], [exif, exif],
            [.init(type: "sRGB", body: Data())],
            [.init(type: "sRGB", body: Data([0, 0]))],
            [.init(type: "sRGB", body: Data([4]))],
            [.init(type: "eXIf", body: Data(exif.body.dropLast()))],
            [.init(type: "eXIf", body: exif.body + Data([0]))],
            [.init(type: "eXIf", body: T020ReviewPNG.exif(width: 3, height: 5))],
            [.init(type: "eXIf", body: wrongOffset)], [.init(type: "eXIf", body: wrongTag)]
        ]
        for chunks in metadata {
            reviewMetadataRefusal(fixture, png: try T020ReviewPNG.withMetadata(
                fixture.manifest.pages[0].sanitizedPNG, chunks))
        }
        for chunk in [srgb, exif] {
            var late = base
            late.insert(chunk, at: late.count - 1) // after all IDAT, before IEND.
            reviewMetadataRefusal(fixture, png: T020ReviewPNG.assemble(late))
        }
    }

    func testReviewPNGChunkOrderCRCAndTerminationRefuseBeforeImageIO() throws {
        let fixture = try T020Fixture.make()
        try assertAccept(fixture)
        let base = try T020ReviewPNG.pixelChunks(fixture.manifest.pages[0].sanitizedPNG)
        let idat = base.filter { $0.type == "IDAT" }.reduce(into: Data()) { $0.append($1.body) }
        let midpoint = idat.count / 2
        let ihdr = base[0], end = base[base.count - 1]
        let srgb = T020ReviewPNG.Chunk(type: "sRGB", body: Data([0]))
        let malformed = [
            T020ReviewPNG.assemble([ihdr, ihdr] + Array(base.dropFirst())),
            T020ReviewPNG.assemble([ihdr, end]), // no IDAT.
            T020ReviewPNG.assemble([ihdr, .init(type: "IDAT", body: Data(idat.prefix(midpoint))),
                                   srgb, .init(type: "IDAT", body: Data(idat.dropFirst(midpoint))), end]),
            T020ReviewPNG.assemble(base) + Data([0]),
            T020ReviewPNG.assemble(base + [end])
        ]
        for png in malformed { reviewMetadataRefusal(fixture, png: png) }
        var badCRC = try T020ReviewPNG.withMetadata(fixture.manifest.pages[0].sanitizedPNG, [srgb])
        // IHDR ends at 33; 13-byte sRGB chunk ends at 46. Alter CRC, not data.
        badCRC[45] ^= 1
        reviewMetadataRefusal(fixture, png: badCRC)
    }

    private func reviewTrace(pageCount: Int) -> [T020ReviewEvent] {
        let stages: [RuntimeRasterNativeStage] = [.pngSource, .pngProperties, .pngDecode,
            .bmpSource, .bmpProperties, .bmpDecode, .coreGraphicsDraw, .pdfKitDraw]
        return (0..<pageCount).flatMap { page in stages.map { .init(stage: $0, page: page) } }
    }

    private func reviewPerturbation(_ stage: RuntimeRasterNativeStage, page: Int,
                                    failure: RuntimeRasterVerificationError,
                                    file: StaticString = #filePath, line: UInt = #line) throws {
        // Full coverage, binding, hashes and masks are valid before requesting a
        // single-channel change. The second page differs from the first.
        var first = T020Fixture.Page.pattern(width: 7, height: 3)
        first.masks = [.init(x: 2, y: 1, width: 2, height: 1, fill: .init(red: 0, green: 0, blue: 0))]
        first.applyMasks()
        let fixture = try T020Fixture.make(pages: [first, .pattern(width: 2, height: 9, seed: 2)])
        try assertAccept(fixture, file: file, line: line)
        var events: [T020ReviewEvent] = []
        var requests = 0
        XCTAssertThrowsError(try RuntimeOutputVerifier.verify(fixture.pdf.bytes, manifest: fixture.manifest,
            expectedBinding: fixture.manifest.binding, safePoint: {}, observe: { stage, page in
                if events.count < 32 { events.append(.init(stage: stage, page: page)) }
            }, perturb: { currentStage, currentPage in
                guard currentStage == stage, currentPage == page else { return false }
                requests += 1
                return true
            }), file: file, line: line) { error in
                XCTAssertEqual(error as? RuntimeRasterVerificationError, failure, file: file, line: line)
            }
        XCTAssertEqual(requests, 1, "Exactly one post-native pixel perturbation requested", file: file, line: line)
        let full = reviewTrace(pageCount: 2)
        let target = try XCTUnwrap(full.firstIndex(of: .init(stage: stage, page: page)), file: file, line: line)
        XCTAssertEqual(events, Array(full.prefix(target + 1)), "All prior native stages, no later stage", file: file, line: line)
        try assertAccept(fixture, file: file, line: line) // No perturbation survives this call.
    }

    private func reviewMetadataRefusal(_ fixture: T020Fixture.Case, png: Data,
                                       file: StaticString = #filePath, line: UInt = #line) {
        var changed = fixture
        changed.manifest.pages[0].sanitizedPNG = png
        var events: [T020ReviewEvent] = []
        do {
            let accepted = try RuntimeOutputVerifier.verify(changed.pdf.bytes, manifest: changed.manifest,
                expectedBinding: changed.manifest.binding, safePoint: {}, observe: { stage, page in
                    if events.count < 32 { events.append(.init(stage: stage, page: page)) }
                }, perturb: { _, _ in false })
            XCTAssertEqual(accepted.pages[0].decodedPixelSHA256, fixture.manifest.pages[0].sanitizedPixelSHA256,
                           file: file, line: line)
            XCTAssertEqual(accepted.pages[0].coreGraphicsRenderSHA256, fixture.manifest.pages[0].sanitizedPixelSHA256,
                           file: file, line: line)
            XCTAssertEqual(accepted.pages[0].pdfKitRenderSHA256, fixture.manifest.pages[0].sanitizedPixelSHA256,
                           file: file, line: line)
            XCTFail("False acceptance: unsupported PNG metadata returned verified native receipts", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? RuntimeRasterVerificationError, .imageDecodeFailed, file: file, line: line)
        }
        XCTAssertEqual(events, [], "Refusal must precede ANY verifier ImageIO source/properties/decode call", file: file, line: line)
    }
}

nonisolated private struct T020ReviewEvent: Equatable {
    let stage: RuntimeRasterNativeStage
    let page: Int
}

/// Bounded test-only PNG assembly, CRC and fixed metadata bytes. Does not invoke
/// production admission or modify the existing PNG generator/decoder/assertions.
nonisolated private enum T020ReviewPNG {
    struct Chunk { var type: String; var body: Data }
    enum Failure: Error { case fixture }

    static func chunks(_ png: Data) throws -> [Chunk] {
        guard png.count >= 8, png.count <= 8_192,
              Array(png.prefix(8)) == [137, 80, 78, 71, 13, 10, 26, 10] else { throw Failure.fixture }
        var chunks: [Chunk] = []
        var offset = 8
        while offset < png.count {
            guard chunks.count < 32, png.count - offset >= 12 else { throw Failure.fixture }
            let length = png[offset..<(offset + 4)].reduce(0) { ($0 << 8) | Int($1) }
            guard length <= png.count - offset - 12 else { throw Failure.fixture }
            let chunk = Chunk(type: String(decoding: png[(offset + 4)..<(offset + 8)], as: UTF8.self),
                              body: Data(png[(offset + 8)..<(offset + 8 + length)]))
            guard encode(chunk) == Data(png[offset..<(offset + length + 12)]) else { throw Failure.fixture }
            chunks.append(chunk)
            offset += length + 12
        }
        return chunks
    }

    static func pixelChunks(_ png: Data) throws -> [Chunk] {
        try chunks(png).filter { ["IHDR", "IDAT", "IEND"].contains($0.type) }
    }

    // Insert into the unchanged ordinary PNG: all original chunks/IDAT bytes
    // survive. Used for the zTXt/iTXt and unknown-ancillary counterexamples.
    static func insertingMetadata(_ png: Data, _ metadata: [Chunk]) throws -> Data {
        var chunks = try chunks(png)
        guard let index = chunks.firstIndex(where: { $0.type == "IDAT" }) else { throw Failure.fixture }
        chunks.insert(contentsOf: metadata, at: index)
        return assemble(chunks)
    }

    static func withMetadata(_ png: Data, _ metadata: [Chunk]) throws -> Data {
        var chunks = try pixelChunks(png)
        chunks.insert(contentsOf: metadata, at: 1)
        return assemble(chunks)
    }

    static func assemble(_ chunks: [Chunk]) -> Data {
        chunks.reduce(into: Data([137, 80, 78, 71, 13, 10, 26, 10])) { $0.append(encode($1)) }
    }

    private static func encode(_ chunk: Chunk) -> Data {
        let name = Data(chunk.type.utf8)
        precondition(name.count == 4 && chunk.body.count <= 4_096)
        let payload = name + chunk.body
        var crc = UInt32.max
        for byte in payload {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ ((crc & 1) == 1 ? 0xedb88320 : 0) }
        }
        func big(_ value: UInt32) -> Data {
            Data([UInt8(truncatingIfNeeded: value >> 24), UInt8(truncatingIfNeeded: value >> 16),
                  UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)])
        }
        return big(UInt32(chunk.body.count)) + payload + big(crc ^ UInt32.max)
    }

    // Independent copy of the owner-supplied 2x2 native eXIf provenance. The
    // dimension fields are at TIFF offsets 36 and 48 (uint32, big-endian).
    static func exif(width: Int, height: Int) -> Data {
        var bytes = hex("4d4d002a00000008000187690004000000010000001a000000000002a00200040000000100000002a0030004000000010000000200000000")
        for (offset, value) in [(36, width), (48, height)] {
            for byte in 0..<4 { bytes[offset + byte] = UInt8(truncatingIfNeeded: value >> (24 - 8 * byte)) }
        }
        return bytes
    }

    private static func hex(_ string: String) -> Data {
        let bytes = Array(string.utf8)
        precondition(bytes.count % 2 == 0)
        func nibble(_ byte: UInt8) -> UInt8 { byte <= 57 ? byte - 48 : byte - 87 }
        return Data(stride(from: 0, to: bytes.count, by: 2).map { nibble(bytes[$0]) * 16 + nibble(bytes[$0 + 1]) })
    }

    // Fixed Python stdlib zlib payloads, never inflated by Swift
    // fixture helpers. Expansions are small fixed synthetic values, not a bomb.
    static var ztxt: Data { Data("Comment\0".utf8) + Data([0]) + hex("78da0b3130325048ca2fcd4b494d51c84d2d494c492c49d4e30a1915a68d3000667a7801") }
    static var itxt: Data { Data("Comment\0".utf8) + Data([1, 0]) + Data("en\0Comment\0".utf8) + hex("78da0b313032502849ad28495548ca2fca4b5538bc528f2b6454905c41002ff572a1") }
    static var iccp: Data { Data("T020 RGB\0".utf8) + Data([0]) + hex("78da636060fcc300044c020c0cb979254541ee4e0a1191510aecaf18b8197819c02031b9b8c03120c0870127f8768d8111445fd60d31303260200d70a6a4162703e90f409c9d5c5054c2c0c0180364cb97971480d83540b64811d05140f604103b1dc25e02622741d83bc06a42829c81ec3340365f3a847d07c44e82b0df80d850bb404010e45685a4fcd2bc94d41405a0c719a80c4a522b4a4034d89ee2cabc928cd492cc6485b4cc8a92d2a25406065038a3871f422c7f310383c5370606e68908b1a4290c0cdb5b191824ee20c454163230f003c5b65d492e2d2a835acdc864ccc040880f00bfc147f4") }
}
#endif
