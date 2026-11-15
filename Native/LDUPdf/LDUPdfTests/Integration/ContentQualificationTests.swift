#if DEBUG
import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// T016 bounded qualification. The recorded native result remains FAIL pending
/// parent execution of this diagnosis/oracle correction. Scope check: selected
/// Open/Edit + Save As a new copy; one sandboxed descriptor-only worker/operation;
/// no new file authority, brokers, journals or recovery infrastructure.
@MainActor final class ContentQualificationTests: XCTestCase {
    func testTextReplacementRemovesOriginalAndFullSaveMatchesIndependentLayout() async throws {
        let source = ContentFixture.pdf()
        try await withFiles(source, mode: "editText") { files, _, reply in
            let output = try await files.success(reply)
            let expected = ContentFixture.pdf(text: "NEW_T016")
            try ContentOracle.text(output, contains: ["NEW_T016", "KEEP_P1", "KEEP_P2"], absent: ["OLD_T016"])
            try ContentOracle.samePlacement(output, expected: expected, token: "NEW_T016", page: 0)
            XCTAssertEqual(try ContentOracle.pixels(output, page: 0), try ContentOracle.pixels(expected, page: 0),
                "Independent CG render must match the replacement at its intended baseline, with no stale overlay")
            try ContentOracle.untouched(source, output)
            XCTAssertNotEqual(output, source)
        }
    }

    func testSubsetMissingGlyphRequiresSubstitutionReviewAndNoStage() async throws {
        let source = ContentFixture.pdf(subset: true)
        try ContentOracle.subsetHasOnlyA(source)
        try await withFiles(source, mode: "editSubset") { files, client, reply in
            XCTAssertEqual(reply.error?.code, .fidelityRequiresReview,
                "Replacing A with AZ needs U+005A, absent from the actual Type3 subset; no silent .notdef or substituted font")
            XCTAssertNil(reply.stage)
            XCTAssertTrue(client.lastFoundationObservationForQualification?.diagnostics.contains(where: { $0.category == "edit-subset-review" }) == true,
                "An unrelated foundation fidelity refusal cannot qualify missing-glyph review")
            let bytes = try await files.stageBytes(); XCTAssertTrue(bytes.isEmpty)
        }
    }

    func testReplacingOneSharedImageOccurrenceKeepsOtherOccurrencesByteIdentical() async throws {
        let source = ContentFixture.pdf()
        try ContentOracle.sharedImagePrecondition(source)
        try await withFiles(source, mode: "editImage") { files, _, reply in
            let output = try await files.success(reply)
            let expected = ContentFixture.pdf(blueFirstImage: true)
            try ContentOracle.text(output, contains: ["OLD_T016", "KEEP_P1", "KEEP_P2"], absent: ["NEW_T016"])
            XCTAssertEqual(try ContentOracle.pixels(output, page: 0), try ContentOracle.pixels(expected, page: 0),
                "Only the first occurrence turns blue; the second occurrence on the SAME page stays red")
            try ContentOracle.untouched(source, output)
            let originalImages = try ContentOracle.images(source, page: 1)
            let savedImages = try ContentOracle.images(output, page: 1)
            XCTAssertEqual(savedImages, originalImages, "Every independently decoded image byte on page 2 is exact")
        }
    }

    func testRemovedObjectInvalidatesNativeSelectionAndTextHandleCacheBeforeReuse() async throws {
        try await withFiles(ContentFixture.pdf(), mode: "editStaleHandle") { files, client, reply in
            XCTAssertEqual(reply.error?.code, .revisionConflict,
                "The probe removes real text, closes its text handle, and then tries the old locator through the same resolver")
            XCTAssertTrue(client.lastFoundationObservationForQualification?.diagnostics.contains(where: { $0.category == "edit-stale-rejected" }) == true)
            XCTAssertNil(reply.stage)
            let bytes = try await files.stageBytes(); XCTAssertTrue(bytes.isEmpty)
        }
    }

    func testSavedEditRejectsOldRevisionPageSessionAndFingerprintSelectionTokens() async throws {
        try await withFiles(ContentFixture.pdf(), mode: "editText") { files, _, reply in
            let output = try await files.success(reply)
            try ContentOracle.text(output, contains: ["NEW_T016"], absent: ["OLD_T016"])
            let oldID = files.transport.sources[0].revision.revisionID
            let newID = RevisionID(rawValue: UUID()), page = files.manifest.pageIDs[0]
            let session = files.transport.operation.sessionID
            let oldHash = contentHash(files.bytes), newHash = contentHash(output)
            let context = SelectionContext(sessionID: session, revisionID: newID,
                pages: [PageContentIdentity(pageID: page, contentFingerprint: newHash)])
            func token(_ s: SessionID, _ r: RevisionID, _ p: PageID, _ h: String) -> SelectionToken {
                SelectionToken(sessionID: s, revisionID: r, pageID: p, engineObjectLocator: "page0/object0",
                    boundingQuads: [], contentFingerprint: h)
            }
            XCTAssertNoThrow(try token(session, newID, page, newHash).validate(in: context))
            for stale in [token(session, oldID, page, oldHash),
                          token(SessionID(rawValue: UUID()), newID, page, newHash),
                          token(session, newID, PageID(rawValue: UUID()), newHash),
                          token(session, newID, page, oldHash)] {
                XCTAssertThrowsError(try stale.validate(in: context)) { error in
                    XCTAssertEqual((error as? OperationError)?.code, .revisionConflict)
                }
            }
            // This covers existing domain admission against the actual saved
            // bytes. SessionStore commit/undo and editor hit testing remain T031+.
        }
    }

    func testPairedUntouchedResourceLossIsRefusedAfterRealEditAndFullSave() async throws {
        try await withFiles(ContentFixture.pdf(), mode: "editLoseUntouchedImage") { files, client, reply in
            XCTAssertEqual(reply.error?.code, .fidelityRequiresReview,
                "A real successful text edit cannot authorize changing an untouched image stream")
            XCTAssertTrue(client.lastFoundationObservationForQualification?.diagnostics.contains(where: { $0.category == "edit-untouched-loss" }) == true,
                "Must reach independent inventory after the actual edit/full save")
            XCTAssertNil(reply.stage)
            let bytes = try await files.stageBytes(); XCTAssertTrue(bytes.isEmpty)
        }
    }

    /// The original paired test's generic refusal can be satisfied by an added
    /// resource on page 1 before the detector ever examines the changed image.
    /// Keep it, and require this narrower cause separately. This must remain RED
    /// while ExtGState additions, font/name changes or any other earlier failure
    /// mask the actual image-stream difference.
    func testUntouchedImageLossMustReportImageBytesRatherThanAddedResources() async throws {
        try await withFiles(ContentFixture.pdf(), mode: "editLoseUntouchedImage") { files, client, reply in
            try await requireOriginalImageLossRefusal(files, client: client, reply: reply)
        }
    }

    /// Both calls use the exact same source and existing signed-worker route.
    /// A refused control is a failed qualification, even if the loss call also
    /// refuses. The control must satisfy the original independent edit oracles.
    func testUntouchedImageLossRequiresAnIndependentlyVerifiedSuccessfulControl() async throws {
        let source = ContentFixture.pdf()
        try ContentOracle.sharedImagePrecondition(source)
        try await withFiles(source, mode: "editText") { files, _, reply in
            let output = try await files.success(reply)
            let expected = ContentFixture.pdf(text: "NEW_T016")
            try ContentOracle.text(output, contains: ["NEW_T016", "KEEP_P1", "KEEP_P2"], absent: ["OLD_T016"])
            try ContentOracle.samePlacement(output, expected: expected, token: "NEW_T016", page: 0)
            XCTAssertEqual(try ContentOracle.pixels(output, page: 0), try ContentOracle.pixels(expected, page: 0))
            try ContentOracle.untouched(source, output)
            XCTAssertNotEqual(output, source)
        }
        try await withFiles(source, mode: "editLoseUntouchedImage") { files, client, reply in
            try await requireOriginalImageLossRefusal(files, client: client, reply: reply)
        }
    }

    private func requireOriginalImageLossRefusal(_ files: ContentFiles, client: DocumentWorkerClient,
        reply: FoundationStageReply) async throws {
        XCTAssertEqual(reply.error?.code, .fidelityRequiresReview)
        XCTAssertNil(reply.stage)
        let bytes = try await files.stageBytes(); XCTAssertTrue(bytes.isEmpty)
        let observation = try XCTUnwrap(client.lastFoundationObservationForQualification)
        XCTAssertTrue(observation.diagnostics.allSatisfy(\.isFixed))
        XCTAssertEqual(observation.diagnostics.map(\.transition), Array(repeating: "pdfium", count: 4))
        XCTAssertEqual(observation.diagnostics.map(\.category), ["edit-untouched-loss", "resource-XObject-entry",
            "difference-stream-bytes", "structure-resources"],
            "Only an original image stream's byte difference can qualify this loss case; an added-resource refusal cannot")
    }

    /// The actual signed-worker captures lost the selected page's F1/Keep/Unused
    /// names, including the unused Times-Roman entry. Rendering cannot observe
    /// that last loss. Check the complete original Type1 dictionaries directly
    /// after BOTH positive modes; do not change the fixture or the eight tests.
    func testBothPositiveEditsRetainEveryOriginalNamedFontDictionaryIncludingUnused() async throws {
        let source = ContentFixture.pdf()
        let original = try (0..<2).map { try ContentOracle.originalNamedFontDictionaries(source, page: $0) }
        XCTAssertEqual(original[0], original[1])
        XCTAssertEqual(original[0]["Unused"]?["BaseFont"], "Times-Roman")
        for mode in ["editText", "editImage"] {
            try await withFiles(source, mode: mode) { files, _, reply in
                let output = try await files.success(reply)
                for page in 0..<2 {
                    XCTAssertEqual(try ContentOracle.originalNamedFontDictionaries(output, page: page), original[page],
                        "Every original font name and dictionary must survive, including unused resources: \(mode), page \(page)")
                }
            }
        }
    }

    // Additive conservation controls. All source variants are synthetic copies;
    // the original eight methods, ninth font test and base fixture stay exact.
    func testConservationAllocatesEditedNamesAroundExistingCollisions() async throws {
        let source = try ContentConservationFixture.make(.nameCollision)
        for mode in ["editText", "editImage"] {
            try await withFiles(source, mode: mode) { files, _, reply in
                let output = try await files.success(reply)
                try ContentOracle.untouched(source, output)
                XCTAssertEqual(try ContentOracle.originalNamedFontDictionaries(output, page: 0),
                    try ContentOracle.originalNamedFontDictionaries(source, page: 0))
                let expected = mode == "editText" ? ContentFixture.pdf(text: "NEW_T016") : ContentFixture.pdf(blueFirstImage: true)
                XCTAssertEqual(try ContentOracle.pixels(output, page: 0), try ContentOracle.pixels(expected, page: 0))
                try ContentConservationFixture.originalCollisionBindingsSurvive(source, output)
            }
        }
    }

    func testConservationBalancesGraphicsScopeAcrossTheEntireContentArray() async throws {
        let source = try ContentConservationFixture.make(.neutralSplitScope)
        try await withFiles(source, mode: "editText") { files, _, reply in
            let output = try await files.success(reply)
            XCTAssertEqual(try ContentOracle.pixels(output, page: 0),
                try ContentOracle.pixels(ContentFixture.pdf(text: "NEW_T016"), page: 0))
            try ContentOracle.untouched(source, output)
        }
    }

    func testConservationRefusesDuplicateEquivalentResourceIdentities() async throws {
        try await requireConservationSourceRefusal(.duplicateFontBinding)
    }

    func testConservationRefusesAmbiguousOverlappingOccurrenceProvenance() async throws {
        try await requireConservationSourceRefusal(.duplicateOccurrence)
    }

    func testConservationRefusesNestedFontUnicodeMaskAndFormResources() async throws {
        for variant in [ContentConservationFixture.Variant.nestedFontDescriptor, .toUnicode, .imageMask, .nestedForm] {
            try await requireConservationSourceRefusal(variant)
        }
    }

    func testConservationRefusesInheritedResourceBindings() async throws {
        try await requireConservationSourceRefusal(.inheritedResources)
    }

    func testConservationRefusesNondefaultAlphaBlendUnknownAndUnbalancedScopes() async throws {
        for variant in [ContentConservationFixture.Variant.alpha, .blend, .unknownState, .unbalancedArrayScope] {
            try await requireConservationSourceRefusal(variant)
        }
    }

    /// Coalescing admits only complete lexical boundaries. The former helper's
    /// inserted newline must not authorize words, strings or TJ arrays split
    /// across streams, even when the joined grammar would look acceptable.
    func testCoalescingRefusesUncertainContentStreamTokenBoundaries() async throws {
        for variant in ContentCoalescingBoundaryFixture.Variant.allCases {
            let source = try ContentCoalescingBoundaryFixture.make(variant)
            try await withFiles(source, mode: "editText") { files, client, reply in
                XCTAssertEqual(reply.error?.code, .unsupportedContent,
                    "Unproven content boundary must refuse before mutation: \(variant)")
                XCTAssertNil(reply.stage)
                let bytes = try await files.stageBytes(); XCTAssertTrue(bytes.isEmpty)
                XCTAssertFalse(client.lastFoundationObservationForQualification?.diagnostics.contains(where: {
                    $0.category == "edit-untouched-loss"
                }) == true, "Boundary refusal cannot be qualified by a later image-loss failure")
            }
        }
    }

    private func requireConservationSourceRefusal(_ variant: ContentConservationFixture.Variant) async throws {
        try await withFiles(try ContentConservationFixture.make(variant), mode: "editText") { files, client, reply in
            XCTAssertEqual(reply.error?.code, .unsupportedContent, "Unsupported conservation source must refuse: \(variant)")
            XCTAssertNil(reply.stage)
            let bytes = try await files.stageBytes(); XCTAssertTrue(bytes.isEmpty)
            XCTAssertFalse(client.lastFoundationObservationForQualification?.diagnostics.contains(where: {
                $0.category == "edit-untouched-loss"
            }) == true, "Unsupported provenance is distinct from the existing post-production image-loss oracle")
        }
    }

    private func withFiles(_ bytes: Data, mode: String,
        _ body: @MainActor (ContentFiles, DocumentWorkerClient, FoundationStageReply) async throws -> Void) async throws {
        let sourceEvidence = XCTAttachment(data: bytes, uniformTypeIdentifier: "com.adobe.pdf")
        sourceEvidence.name = "T016 synthetic source " + mode
        sourceEvidence.lifetime = .keepAlways
        add(sourceEvidence)
        let files = try await ContentFiles.create(bytes)
        let client = DocumentWorkerClient()
        do {
            if let supported = FoundationQualificationMode(rawValue: mode) { client.armFoundationForQualification(supported) }
            let reply = try await client.execute(files.request, credential: nil, sources: [files.source], stages: [files.stage])
            // Keep only the existing bounded fixed labels in xcresult, including
            // when success() throws because a positive edit was refused.
            let diagnostics = client.lastFoundationObservationForQualification?.diagnostics ?? []
            XCTContext.runActivity(named: "T016 fixed fidelity diagnostics") { activity in
                let labels = diagnostics.filter(\.isFixed).map { $0.transition + ":" + $0.category }
                let attachment = XCTAttachment(string: labels.joined(separator: "\n"))
                attachment.lifetime = .keepAlways
                activity.add(attachment)
            }
            try await body(files, client, reply)
            XCTAssertNotNil(reply.cleanup); XCTAssertTrue(client.foundationDrained)
            let original = try await files.sourceBytes(); XCTAssertEqual(original, bytes, "Read-only selected source stays byte-identical")
        } catch { client.close(); try? await files.close(); throw error }
        client.close(); try await files.close()
    }
}

private nonisolated func contentHash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

nonisolated struct ContentFiles: Sendable {
    let root: URL, source: FileHandle, stage: FileHandle, bytes: Data
    let transport: WorkerTransportRequest, manifest: PageManifest
    var request: FoundationStageRequest { FoundationStageRequest(transport: transport, manifest: manifest, phase: .roundTrip) }
    func sourceBytes() async throws -> Data { try await read(source) }
    func stageBytes() async throws -> Data { try await read(stage) }
    func success(_ reply: FoundationStageReply) async throws -> Data {
        XCTAssertNil(reply.error, "A refusal is not positive edit qualification")
        let receipt = try XCTUnwrap(reply.stage)
        let output = try await stageBytes()
        XCTAssertEqual(receipt.contentHash, contentHash(output)); XCTAssertEqual(receipt.byteCount, Int64(output.count))
        XCTAssertTrue(output.starts(with: Data("%PDF-".utf8)))
        return output
    }
    private func read(_ file: FileHandle) async throws -> Data {
        try await Task.detached {
            var info = stat()
            guard fstat(file.fileDescriptor, &info) == 0, info.st_size >= 0,
                  info.st_size <= WorkerTransportCodec.maximumStageBytes else { throw OperationError(code: .verificationFailed) }
            if info.st_size == 0 { return Data() }
            return try FoundationStageHostIO.read(file, limit: Int64(info.st_size))
        }.value
    }
    func close() async throws {
        try await Task.detached {
            defer { try? FileManager.default.removeItem(at: root) }
            defer { try? stage.close() }
            try source.close()
        }.value
    }
    static func create(_ bytes: Data) async throws -> Self {
        try await Task.detached {
            let root = try physicalTestTemporaryDirectory().appendingPathComponent("T016-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            var sourceFD: Int32 = -1, stageFD: Int32 = -1
            do {
                let input = root.appendingPathComponent("selected.pdf"), output = root.appendingPathComponent("private-stage.pdf")
                guard FileManager.default.createFile(atPath: input.path, contents: bytes, attributes: [.posixPermissions: 0o600]) else {
                    throw OperationError(code: .verificationFailed)
                }
                sourceFD = Darwin.open(input.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
                guard sourceFD >= 0 else { throw OperationError(code: .verificationFailed) }
                stageFD = Darwin.open(output.path, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
                guard stageFD >= 0 else { throw OperationError(code: .verificationFailed) }
                func identity(_ fd: Int32) throws -> Data {
                    var info = stat(); guard fstat(fd, &info) == 0 else { throw OperationError(code: .verificationFailed) }
                    return FoundationStageHostIO.identity(info)
                }
                let session = SessionID(rawValue: UUID()), revision = RevisionID(rawValue: UUID())
                let pages = [PageID(rawValue: UUID()), PageID(rawValue: UUID())]
                let operation = OperationRequest(operationID: UUID(), sessionID: session, expectedRevisionID: revision,
                    command: .foundationRoundTrip(regenerating: OrderedPageRange(pageIDs: [pages[0]])), idempotencyKey: UUID())
                let hash = contentHash(bytes)
                let descriptor = WorkerSourceDescriptor(operationID: operation.operationID, sessionID: session,
                    revision: RevisionBinding(revisionID: revision, contentHash: hash),
                    identity: SourceIdentity(resourceIdentifier: try identity(sourceFD), contentHash: hash), byteCount: Int64(bytes.count))
                return Self(root: root, source: FileHandle(fileDescriptor: sourceFD, closeOnDealloc: false),
                    stage: FileHandle(fileDescriptor: stageFD, closeOnDealloc: false), bytes: bytes,
                    transport: WorkerTransportRequest(schemaVersion: 1, operation: operation, sources: [descriptor],
                        stage: WorkerStageDescriptor(stageID: UUID(), resourceIdentifier: try identity(stageFD), byteLimit: WorkerTransportCodec.maximumStageBytes)),
                    manifest: PageManifest(pageIDs: pages))
            } catch {
                if sourceFD >= 0 { _ = Darwin.close(sourceFD) }; if stageFD >= 0 { _ = Darwin.close(stageFD) }
                try? FileManager.default.removeItem(at: root); throw error
            }
        }.value
    }
}

nonisolated enum ContentFixture {
    /// One shared image XObject: twice on page 1 and once on page 2. An unused
    /// font and Info dictionary make accidental resource/metadata loss observable.
    static func pdf(text: String = "OLD_T016", subset: Bool = false, blueFirstImage: Bool = false,
                    subsetGlyph: String = "A") -> Data {
        let first = subset ? subsetGlyph : text
        let image = blueFirstImage ? "ImBlue" : "ImShared"
        let page1 = "BT /F1 18 Tf 1 0 0 1 32 160 Tm (\(first)) Tj ET\nBT /Keep 12 Tf 1 0 0 1 32 206 Tm (KEEP_P1) Tj ET\nq 40 0 0 40 32 36 cm /\(image) Do Q\nq 40 0 0 40 140 36 cm /ImShared Do Q\n"
        let page2 = "BT /Keep 12 Tf 1 0 0 1 32 206 Tm (KEEP_P2) Tj ET\nq 40 0 0 40 140 36 cm /ImShared Do Q\n"
        let glyph = "600 0 0 0 600 700 d1 60 0 480 700 re f\n"
        let cmap = "/CIDInit /ProcSet findresource begin 12 dict begin begincmap /CIDSystemInfo << /Registry (T016) /Ordering (Subset) /Supplement 0 >> def /CMapName /T016 def /CMapType 2 def 1 begincodespacerange <00> <FF> endcodespacerange 1 beginbfchar <41> <0041> endbfchar endcmap CMapName currentdict /CMap defineresource pop end end\n"
        let font = subset ? "<< /Type /Font /Subtype /Type3 /BaseFont /ABCDEF+T016Subset /Name /ABCDEF+T016Subset /FontBBox [0 0 600 700] /FontMatrix [0.001 0 0 0.001 0 0] /CharProcs << /A 11 0 R >> /Encoding << /Type /Encoding /Differences [65 /A] >> /FirstChar 65 /LastChar 65 /Widths [600] /Resources << >> /ToUnicode 12 0 R >>" : "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>"
        let resources = "<< /Font << /F1 5 0 R /Keep 6 0 R /Unused 7 0 R >> /XObject << /ImShared 10 0 R\(blueFirstImage ? " /ImBlue 13 0 R" : "") >> >>"
        var objects: [Data] = [
            Data("<< /Type /Catalog /Pages 2 0 R >>".utf8),
            Data("<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>".utf8),
            Data("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 240 240] /Resources \(resources) /Contents 8 0 R >>".utf8),
            Data("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 240 240] /Resources \(resources) /Contents 9 0 R >>".utf8),
            Data(font.utf8), Data("<< /Type /Font /Subtype /Type1 /BaseFont /Courier >>".utf8),
            Data("<< /Type /Font /Subtype /Type1 /BaseFont /Times-Roman >>".utf8),
            stream(Data(page1.utf8)), stream(Data(page2.utf8)),
            stream(Data(Array(repeating: [UInt8(255), 0, 0], count: 4).flatMap { $0 }), attributes: "/Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceRGB /BitsPerComponent 8"),
            stream(Data(glyph.utf8)), stream(Data(cmap.utf8))]
        // Object 13 is always an image, object 14 always the document information.
        objects.append(stream(Data(Array(repeating: [UInt8(0), 0, 255], count: 4).flatMap { $0 }), attributes: "/Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceRGB /BitsPerComponent 8"))
        objects.append(Data("<< /Title (T016 synthetic only) /Author (LDUPdf qualification) >>".utf8))
        var result = Data("%PDF-1.7\n".utf8), offsets = [0]
        for (index, object) in objects.enumerated() {
            offsets.append(result.count); result.append(Data("\(index + 1) 0 obj\n".utf8)); result.append(object); result.append(Data("\nendobj\n".utf8))
        }
        let xref = result.count
        result.append(Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8))
        for offset in offsets.dropFirst() { result.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        result.append(Data("trailer << /Size \(objects.count + 1) /Root 1 0 R /Info 14 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return result
    }
    private static func stream(_ bytes: Data, attributes: String = "") -> Data {
        var result = Data("<< \(attributes) /Length \(bytes.count) >>\nstream\n".utf8)
        result.append(bytes); result.append(Data("\nendstream".utf8)); return result
    }
}

// Test-only builder for the known fourteen-object synthetic fixture. Rebuild
// lengths and xref after edits; never patch arbitrary PDFs or producer output.
private nonisolated enum ContentConservationFixture {
    enum Variant: Equatable { case nameCollision, neutralSplitScope, duplicateFontBinding, duplicateOccurrence
        case nestedFontDescriptor, toUnicode, imageMask, nestedForm, inheritedResources
        case alpha, blend, unknownState, unbalancedArrayScope }
    static func make(_ variant: Variant) throws -> Data {
        let source = ContentFixture.pdf()
        var objects: [Data] = []
        for id in 1...14 {
            let header = Data("\(id) 0 obj\n".utf8)
            let begin = try XCTUnwrap(source.range(of: header)).upperBound
            let end = try XCTUnwrap(source.range(of: Data("\nendobj\n".utf8), in: begin..<source.endIndex)).lowerBound
            objects.append(source.subdata(in: begin..<end))
        }
        func replace(_ index: Int, _ from: String, _ to: String) throws {
            let range = try XCTUnwrap(objects[index].range(of: Data(from.utf8)))
            objects[index].replaceSubrange(range, with: Data(to.utf8))
        }
        func add(_ value: Data) -> Int { objects.append(value); return objects.count }
        func stream(_ bytes: Data) -> Data {
            var value = Data("<< /Length \(bytes.count) >>\nstream\n".utf8)
            value.append(bytes); value.append(Data("\nendstream".utf8)); return value
        }
        let contentStart = try XCTUnwrap(objects[7].range(of: Data("stream\n".utf8))).upperBound
        let contentEnd = try XCTUnwrap(objects[7].range(of: Data("\nendstream".utf8))).lowerBound
        let content = objects[7].subdata(in: contentStart..<contentEnd)
        switch variant {
        case .nameCollision:
            // Existing aliases and generated-looking names must retain identity;
            // edited objects must find fresh names without overwriting these.
            try replace(2, "/Unused 7 0 R", "/Unused 7 0 R /T016Font1 7 0 R /FXF1 6 0 R")
            try replace(2, "/ImShared 10 0 R", "/ImShared 10 0 R /T016Image1 10 0 R /FXX1 10 0 R")
        case .duplicateFontBinding:
            let duplicate = add(objects[5])
            try replace(2, "/Unused 7 0 R", "/Unused 7 0 R /Duplicate \(duplicate) 0 R")
        case .duplicateOccurrence:
            let text = String(decoding: content, as: UTF8.self).replacingOccurrences(of: "140 36 cm", with: "32 36 cm")
            objects[7] = stream(Data(text.utf8))
        case .nestedFontDescriptor:
            let descriptor = add(Data("<< /Type /FontDescriptor /FontName /Helvetica /Flags 32 /FontBBox [0 -200 1000 900] /ItalicAngle 0 /Ascent 800 /Descent -200 /CapHeight 700 /StemV 80 >>".utf8))
            try replace(4, "/Encoding /WinAnsiEncoding", "/Encoding /WinAnsiEncoding /FontDescriptor \(descriptor) 0 R")
        case .toUnicode: try replace(4, "/Encoding /WinAnsiEncoding", "/Encoding /WinAnsiEncoding /ToUnicode 12 0 R")
        case .imageMask:
            // A well-formed grayscale soft mask, rather than attaching an RGB
            // image where PDF requires DeviceGray.
            var mask = Data("<< /Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceGray /BitsPerComponent 8 /Length 4 >>\nstream\n".utf8)
            mask.append(Data(repeating: 255, count: 4)); mask.append(Data("\nendstream".utf8))
            let maskID = add(mask)
            try replace(9, "/BitsPerComponent 8", "/BitsPerComponent 8 /SMask \(maskID) 0 R")
        case .nestedForm:
            let form = add(Data("<< /Type /XObject /Subtype /Form /BBox [0 0 1 1] /Resources << >> /Length 0 >>\nstream\n\nendstream".utf8))
            try replace(2, "/ImShared 10 0 R", "/ImShared 10 0 R /Nested \(form) 0 R")
        case .inheritedResources:
            let page = String(decoding: objects[2], as: UTF8.self)
            let begin = try XCTUnwrap(page.range(of: "/Resources ")).lowerBound
            let end = try XCTUnwrap(page.range(of: " /Contents")).lowerBound
            let resourceClause = String(page[begin..<end])
            try replace(1, "/Count 2", "/Count 2 " + resourceClause)
            try replace(2, resourceClause, "")
        case .alpha, .blend, .unknownState:
            let dictionary: String
            switch variant {
            case .alpha: dictionary = "<< /BM /Normal /CA 1 /ca 0.5 >>"
            case .blend: dictionary = "<< /BM /Multiply /CA 1 /ca 1 >>"
            default: dictionary = "<< /BM /Normal /CA 1 /ca 1 /OP true >>"
            }
            try replace(2, "/Resources << /Font", "/Resources << /ExtGState << /State \(dictionary) >> /Font")
            var state = Data("q /State gs\n".utf8); state.append(content); state.append(Data("Q\n".utf8))
            objects[7] = stream(state)
        case .neutralSplitScope, .unbalancedArrayScope:
            var first = Data("q\n".utf8); first.append(content)
            let a = add(stream(first))
            let b = add(stream(Data((variant == .neutralSplitScope ? "Q\n" : "q\n").utf8)))
            try replace(2, "/Contents 8 0 R", "/Contents [\(a) 0 R \(b) 0 R]")
        }
        var result = Data("%PDF-1.7\n".utf8), offsets = [0]
        for (i, object) in objects.enumerated() {
            offsets.append(result.count); result.append(Data("\(i + 1) 0 obj\n".utf8))
            result.append(object); result.append(Data("\nendobj\n".utf8))
        }
        let xref = result.count
        result.append(Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8))
        for offset in offsets.dropFirst() { result.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        result.append(Data("trailer << /Size \(objects.count + 1) /Root 1 0 R /Info 14 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return result
    }
    static func originalCollisionBindingsSurvive(_ source: Data, _ output: Data) throws {
        func bindings(_ bytes: Data) throws -> [String] {
            let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
            let document = try XCTUnwrap(CGPDFDocument(provider)), page = try XCTUnwrap(document.page(at: 1))
            var resources: CGPDFDictionaryRef?, fonts: CGPDFDictionaryRef?, images: CGPDFDictionaryRef?
            XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(page.dictionary), "Resources", &resources))
            XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(resources), "Font", &fonts))
            XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(resources), "XObject", &images))
            var result: [String] = []
            for key in ["T016Font1", "FXF1"] {
                var font: CGPDFDictionaryRef?, name: UnsafePointer<CChar>?
                XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(fonts), key, &font))
                XCTAssertTrue(CGPDFDictionaryGetName(try XCTUnwrap(font), "BaseFont", &name))
                result.append(String(cString: try XCTUnwrap(name)))
            }
            for key in ["T016Image1", "FXX1"] {
                var image: CGPDFStreamRef?, shared: CGPDFStreamRef?
                XCTAssertTrue(CGPDFDictionaryGetStream(try XCTUnwrap(images), key, &image))
                XCTAssertTrue(CGPDFDictionaryGetStream(try XCTUnwrap(images), "ImShared", &shared))
                XCTAssertEqual(image, shared, "Original alias identity must survive")
                var format = CGPDFDataFormat.raw
                let data = try XCTUnwrap(CGPDFStreamCopyData(try XCTUnwrap(image), &format))
                result.append(contentHash(data as Data))
            }
            return result
        }
        XCTAssertEqual(try bindings(output), try bindings(source))
    }
}

// Additive boundary fixtures only. ContentFixture and ContentConservationFixture
// above remain exact; no existing fixture is rewritten to make a positive pass.
private nonisolated enum ContentCoalescingBoundaryFixture {
    enum Variant: CaseIterable { case adjacentWords, splitLiteral, splitTJArray }
    static func make(_ variant: Variant) throws -> Data {
        let source = ContentFixture.pdf()
        var objects: [Data] = []
        for id in 1...14 {
            let begin = try XCTUnwrap(source.range(of: Data("\(id) 0 obj\n".utf8))).upperBound
            let end = try XCTUnwrap(source.range(of: Data("\nendobj\n".utf8), in: begin..<source.endIndex)).lowerBound
            objects.append(source.subdata(in: begin..<end))
        }
        let begin = try XCTUnwrap(objects[7].range(of: Data("stream\n".utf8))).upperBound
        let end = try XCTUnwrap(objects[7].range(of: Data("\nendstream".utf8))).lowerBound
        let content = objects[7].subdata(in: begin..<end)
        let parts: [Data]
        switch variant {
        case .adjacentWords:
            // A separator invented at this boundary changes qQ into q Q.
            parts = [content + Data("q".utf8), Data("Q\n".utf8)]
        case .splitLiteral:
            // Physical EOL alone is insufficient: it can be inside a string.
            let split = try XCTUnwrap(content.range(of: Data("(OLD_".utf8))).upperBound
            parts = [content.subdata(in: 0..<split) + Data("\n".utf8), content.subdata(in: split..<content.endIndex)]
        case .splitTJArray:
            let value = String(decoding: content, as: UTF8.self)
                .replacingOccurrences(of: "(OLD_T016) Tj", with: "[\n(OLD_T016)] TJ")
            let bytes = Data(value.utf8), split = try XCTUnwrap(bytes.range(of: Data("[\n".utf8))).upperBound
            parts = [bytes.subdata(in: 0..<split), bytes.subdata(in: split..<bytes.endIndex)]
        }
        var references: [String] = []
        for part in parts {
            var object = Data("<< /Length \(part.count) >>\nstream\n".utf8)
            object.append(part); object.append(Data("\nendstream".utf8))
            objects.append(object); references.append("\(objects.count) 0 R")
        }
        let old = try XCTUnwrap(objects[2].range(of: Data("/Contents 8 0 R".utf8)))
        objects[2].replaceSubrange(old, with: Data(("/Contents [" + references.joined(separator: " ") + "]").utf8))
        var result = Data("%PDF-1.7\n".utf8), offsets = [0]
        for (index, object) in objects.enumerated() {
            offsets.append(result.count); result.append(Data("\(index + 1) 0 obj\n".utf8))
            result.append(object); result.append(Data("\nendobj\n".utf8))
        }
        let xref = result.count
        result.append(Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8))
        for offset in offsets.dropFirst() { result.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        result.append(Data("trailer << /Size \(objects.count + 1) /Root 1 0 R /Info 14 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return result
    }
}

nonisolated enum ContentOracle {
    private struct ImageReadback { var images: [Data] = []; var failed = false }
    /// This unchanged fixture's three Type1 fonts have name-valued entries only.
    /// Require the full key count and every original key/value; added fonts are
    /// allowed separately. This is an independent host readback, not an engine
    /// inventory normalizer or an embedded/subset-font qualification claim.
    static func originalNamedFontDictionaries(_ bytes: Data, page index: Int) throws -> [String: [String: String]] {
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        let document = try XCTUnwrap(CGPDFDocument(provider)), page = try XCTUnwrap(document.page(at: index + 1))
        var resources: CGPDFDictionaryRef?, fonts: CGPDFDictionaryRef?
        XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(page.dictionary), "Resources", &resources))
        XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(resources), "Font", &fonts))
        let originals = [("F1", ["Type", "Subtype", "BaseFont", "Encoding"]),
                         ("Keep", ["Type", "Subtype", "BaseFont"]),
                         ("Unused", ["Type", "Subtype", "BaseFont"])]
        var result: [String: [String: String]] = [:]
        for (name, keys) in originals {
            var font: CGPDFDictionaryRef?
            XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(fonts), name, &font),
                "Original named font is missing: \(name)")
            let dictionary = try XCTUnwrap(font)
            XCTAssertEqual(CGPDFDictionaryGetCount(dictionary), keys.count, "Complete original font dictionary: \(name)")
            var entries: [String: String] = [:]
            for key in keys {
                var value: UnsafePointer<CChar>?
                XCTAssertTrue(CGPDFDictionaryGetName(dictionary, key, &value))
                entries[key] = String(cString: try XCTUnwrap(value))
            }
            result[name] = entries
        }
        return result
    }
    static func text(_ bytes: Data, contains: [String], absent: [String]) throws {
        let document = try XCTUnwrap(PDFDocument(data: bytes)); XCTAssertEqual(document.pageCount, 2)
        let text = document.string ?? ""
        for token in contains { XCTAssertTrue(text.contains(token), "Missing synthetic token: \(token)") }
        for token in absent { XCTAssertFalse(text.contains(token), "Removed content is still extractable: \(token)") }
    }
    static func samePlacement(_ bytes: Data, expected: Data, token: String, page: Int) throws {
        let actual = try XCTUnwrap(PDFDocument(data: bytes)), oracle = try XCTUnwrap(PDFDocument(data: expected))
        let a = try XCTUnwrap(actual.page(at: page)), b = try XCTUnwrap(oracle.page(at: page))
        let left = try XCTUnwrap(actual.findString(token, withOptions: []).first)
        let right = try XCTUnwrap(oracle.findString(token, withOptions: []).first)
        XCTAssertEqual(left.pages.count, 1); XCTAssertEqual(left.pages.first, a)
        let x = left.bounds(for: a), y = right.bounds(for: b)
        XCTAssertEqual(x.minX, y.minX, accuracy: 0.1); XCTAssertEqual(x.minY, y.minY, accuracy: 0.1)
        XCTAssertEqual(x.width, y.width, accuracy: 0.1); XCTAssertEqual(x.height, y.height, accuracy: 0.1)
    }
    static func pixels(_ bytes: Data, page index: Int, overlay: CGRect? = nil) throws -> Data {
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        let document = try XCTUnwrap(CGPDFDocument(provider)), page = try XCTUnwrap(document.page(at: index + 1))
        var bytes = Data(count: 240 * 240 * 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: 240, height: 240, bitsPerComponent: 8,
                bytesPerRow: 960, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setShouldAntialias(false); context.interpolationQuality = .none
            context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 240, height: 240))
            context.saveGState()
            context.drawPDFPage(page)
            context.restoreGState()
            if let overlay {
                context.setFillColor(CGColor(gray: 0, alpha: 1)); context.fill(overlay)
            }
        }
        return bytes
    }
    static func untouched(_ before: Data, _ after: Data) throws {
        let original = try XCTUnwrap(PDFDocument(data: before)), saved = try XCTUnwrap(PDFDocument(data: after))
        XCTAssertEqual(saved.pageCount, 2)
        XCTAssertTrue(NSDictionary(dictionary: original.documentAttributes ?? [:]).isEqual(to: saved.documentAttributes ?? [:]))
        for i in 0..<2 {
            let a = try XCTUnwrap(original.page(at: i)), b = try XCTUnwrap(saved.page(at: i))
            XCTAssertEqual(a.rotation, b.rotation); XCTAssertEqual(a.bounds(for: .mediaBox), b.bounds(for: .mediaBox))
            XCTAssertEqual(a.bounds(for: .cropBox), b.bounds(for: .cropBox))
        }
        XCTAssertEqual(saved.page(at: 1)?.string, original.page(at: 1)?.string)
        XCTAssertEqual(try pixels(before, page: 1), try pixels(after, page: 1))
        XCTAssertEqual(try images(before, page: 1), try images(after, page: 1))
    }
    static func images(_ bytes: Data, page index: Int) throws -> [Data] {
        let document = try XCTUnwrap(PDFDocument(data: bytes)), page = try XCTUnwrap(document.page(at: index)?.pageRef)
        var resources: CGPDFDictionaryRef?, xobjects: CGPDFDictionaryRef?
        XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(page.dictionary), "Resources", &resources))
        XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(resources), "XObject", &xobjects))
        let box = UnsafeMutablePointer<ImageReadback>.allocate(capacity: 1); box.initialize(to: ImageReadback())
        defer { box.deinitialize(count: 1); box.deallocate() }
        CGPDFDictionaryApplyFunction(try XCTUnwrap(xobjects), { _, object, info in
            guard let info else { return }
            let state = info.assumingMemoryBound(to: ImageReadback.self)
            var stream: CGPDFStreamRef?, subtype: UnsafePointer<CChar>?
            guard CGPDFObjectGetValue(object, .stream, &stream), let stream,
                  let dictionary = CGPDFStreamGetDictionary(stream),
                  CGPDFDictionaryGetName(dictionary, "Subtype", &subtype), let subtype else {
                state.pointee.failed = true; return
            }
            if String(cString: subtype) == "Image" {
                var format = CGPDFDataFormat.raw
                guard let data = CGPDFStreamCopyData(stream, &format) else { state.pointee.failed = true; return }
                var decoded = Data([UInt8(truncatingIfNeeded: format.rawValue)])
                decoded.append(data as Data); state.pointee.images.append(decoded)
            }
        }, box)
        guard !box.pointee.failed else { throw OperationError(code: .verificationFailed) }
        let images = box.pointee.images
        XCTAssertEqual(images.count, 1, "This fixture has exactly one image resource on every untouched page")
        return images.sorted { $0.lexicographicallyPrecedes($1) }
    }
    static func sharedImagePrecondition(_ bytes: Data) throws {
        let document = try XCTUnwrap(PDFDocument(data: bytes))
        var refs: [CGPDFStreamRef] = []
        for i in 0..<2 {
            let page = try XCTUnwrap(document.page(at: i)?.pageRef)
            var resources: CGPDFDictionaryRef?, xobjects: CGPDFDictionaryRef?, image: CGPDFStreamRef?
            XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(page.dictionary), "Resources", &resources))
            XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(resources), "XObject", &xobjects))
            XCTAssertTrue(CGPDFDictionaryGetStream(try XCTUnwrap(xobjects), "ImShared", &image)); refs.append(try XCTUnwrap(image))
        }
        XCTAssertEqual(refs[0], refs[1], "Both pages must refer to the same parsed XObject, not equal copies")
        XCTAssertEqual(try images(bytes, page: 0), try images(bytes, page: 1))
    }
    static func subsetHasOnlyA(_ bytes: Data) throws {
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        let document = try XCTUnwrap(CGPDFDocument(provider)), page = try XCTUnwrap(document.page(at: 1))
        var resources: CGPDFDictionaryRef?, fonts: CGPDFDictionaryRef?, font: CGPDFDictionaryRef?, procs: CGPDFDictionaryRef?
        var encoding: CGPDFDictionaryRef?, differences: CGPDFArrayRef?, widths: CGPDFArrayRef?, matrix: CGPDFArrayRef?
        var name: UnsafePointer<CChar>?, subtype: UnsafePointer<CChar>?, glyph: UnsafePointer<CChar>?
        var a: CGPDFStreamRef?, z: CGPDFStreamRef?, unicode: CGPDFStreamRef?, contents: CGPDFStreamRef?
        var first: CGPDFInteger = 0, last: CGPDFInteger = 0, start: CGPDFInteger = 0, width: CGPDFInteger = 0
        XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(page.dictionary), "Resources", &resources))
        XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(resources), "Font", &fonts))
        XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(fonts), "F1", &font))
        XCTAssertTrue(CGPDFDictionaryGetName(try XCTUnwrap(font), "BaseFont", &name))
        XCTAssertEqual(String(cString: try XCTUnwrap(name)), "ABCDEF+T016Subset")
        XCTAssertTrue(CGPDFDictionaryGetName(try XCTUnwrap(font), "Subtype", &subtype))
        XCTAssertEqual(String(cString: try XCTUnwrap(subtype)), "Type3")
        XCTAssertTrue(CGPDFDictionaryGetInteger(try XCTUnwrap(font), "FirstChar", &first)); XCTAssertEqual(first, 65)
        XCTAssertTrue(CGPDFDictionaryGetInteger(try XCTUnwrap(font), "LastChar", &last)); XCTAssertEqual(last, 65)
        XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(font), "Encoding", &encoding))
        XCTAssertEqual(CGPDFDictionaryGetCount(try XCTUnwrap(encoding)), 2, "Type plus Differences; no base encoding supplies Z")
        var encodingType: UnsafePointer<CChar>?
        XCTAssertTrue(CGPDFDictionaryGetName(try XCTUnwrap(encoding), "Type", &encodingType))
        XCTAssertEqual(String(cString: try XCTUnwrap(encodingType)), "Encoding")
        XCTAssertTrue(CGPDFDictionaryGetArray(try XCTUnwrap(encoding), "Differences", &differences))
        XCTAssertEqual(CGPDFArrayGetCount(try XCTUnwrap(differences)), 2)
        XCTAssertTrue(CGPDFArrayGetInteger(try XCTUnwrap(differences), 0, &start)); XCTAssertEqual(start, 65)
        XCTAssertTrue(CGPDFArrayGetName(try XCTUnwrap(differences), 1, &glyph))
        XCTAssertEqual(String(cString: try XCTUnwrap(glyph)), "A")
        XCTAssertTrue(CGPDFDictionaryGetArray(try XCTUnwrap(font), "Widths", &widths))
        XCTAssertEqual(CGPDFArrayGetCount(try XCTUnwrap(widths)), 1)
        XCTAssertTrue(CGPDFArrayGetInteger(try XCTUnwrap(widths), 0, &width)); XCTAssertEqual(width, 600)
        XCTAssertTrue(CGPDFDictionaryGetArray(try XCTUnwrap(font), "FontMatrix", &matrix))
        XCTAssertEqual(CGPDFArrayGetCount(try XCTUnwrap(matrix)), 6)
        for (index, expected) in [CGPDFReal(0.001), 0, 0, 0.001, 0, 0].enumerated() {
            var value: CGPDFReal = 0
            XCTAssertTrue(CGPDFArrayGetNumber(try XCTUnwrap(matrix), index, &value)); XCTAssertEqual(value, expected)
        }
        XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(font), "CharProcs", &procs))
        XCTAssertEqual(CGPDFDictionaryGetCount(try XCTUnwrap(procs)), 1)
        XCTAssertTrue(CGPDFDictionaryGetStream(try XCTUnwrap(procs), "A", &a))
        XCTAssertFalse(CGPDFDictionaryGetStream(try XCTUnwrap(procs), "Z", &z))
        XCTAssertEqual(try decodedStream(try XCTUnwrap(a)), Data("600 0 0 0 600 700 d1 60 0 480 700 re f\n".utf8))
        XCTAssertTrue(CGPDFDictionaryGetStream(try XCTUnwrap(font), "ToUnicode", &unicode))
        let expectedCMap = "/CIDInit /ProcSet findresource begin 12 dict begin begincmap /CIDSystemInfo << /Registry (T016) /Ordering (Subset) /Supplement 0 >> def /CMapName /T016 def /CMapType 2 def 1 begincodespacerange <00> <FF> endcodespacerange 1 beginbfchar <41> <0041> endbfchar endcmap CMapName currentdict /CMap defineresource pop end end\n"
        XCTAssertEqual(try decodedStream(try XCTUnwrap(unicode)), Data(expectedCMap.utf8),
            "Exactly one Unicode mapping: encoded 0x41 -> U+0041; no U+005A mapping")
        XCTAssertTrue(CGPDFDictionaryGetStream(try XCTUnwrap(page.dictionary), "Contents", &contents))
        let operators = String(decoding: try decodedStream(try XCTUnwrap(contents)), as: UTF8.self)
        XCTAssertTrue(operators.hasPrefix("BT /F1 18 Tf 1 0 0 1 32 160 Tm (A) Tj ET\n"),
            "The page must actually paint code 0x41 with the subset, not merely carry an unused font")

        // PDFKit does not extract this Type3 fixture. CoreGraphics must render
        // the actual A CharProc as the independently drawn PDF-space rectangle:
        // (60,0,480,700) * 0.001 * 18pt, translated to the (32,160) baseline.
        let blank = ContentFixture.pdf(subset: true, subsetGlyph: "")
        let actual = try pixels(bytes, page: 0)
        XCTAssertNotEqual(actual, try pixels(blank, page: 0), "The encoded A must visibly draw")
        let expected = try pixels(blank, page: 0, overlay: CGRect(x: 33.08, y: 160, width: 8.64, height: 12.6))
        XCTAssertEqual(actual, expected, "Actual single-glyph Type3 rendering must match its declared geometry")
    }
    private static func decodedStream(_ stream: CGPDFStreamRef) throws -> Data {
        var format = CGPDFDataFormat.raw
        let data = try XCTUnwrap(CGPDFStreamCopyData(stream, &format))
        XCTAssertEqual(format.rawValue, CGPDFDataFormat.raw.rawValue)
        return data as Data
    }
}
#endif
