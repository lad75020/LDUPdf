import AppKit
import CoreGraphics
import Darwin
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// SOURCE ONLY / UNRUN. Every raster is from the normal signed worker through
/// the production service, canonical store and descriptor/stage channel.
@MainActor final class ReaderTileQualificationTests: XCTestCase {
    func testT037ReaderEnlargementRegistersLiteralBaseAndAPCoordinates() async throws {
        for overlay in [false, true] {
            let f = try await T028TileFixture.makeCompleteness(pageCount: 4)
            addTeardownBlock { try await f.finish() }
            let bytes = overlay ? Self.attachmentBytes(normal: "/AP << /N 8 0 R >>") : T036Fixtures.pdf()
            let url = f.files.url("t037-enlargement.pdf")
            try await T028TileFixture.t030Write(bytes, to: url)
            let session = try await f.reader.open(.init(id: UUID(), selectedURL: url, role: .sourceRead))
            for scale in [1, 2] {
                let width = 300 * scale, height = 400 * scale
                let tile = try await f.reader.renderPage(session: session.sessionID, revision: XCTUnwrap(session.currentRevisionID),
                    viewport: .init(pageID: session.pageIDs[0], pixelWidth: width, pixelHeight: height))
                var expected = Data(repeating: 255, count: width * height * 4)
                let xs = overlay ? 60..<120 : 20..<60
                let ys = overlay ? 260..<320 : 350..<380
                let rgba: [UInt8] = overlay ? [0, 255, 255, 255] : [255, 0, 0, 255]
                for y in (ys.lowerBound * scale)..<(ys.upperBound * scale) {
                    for x in (xs.lowerBound * scale)..<(xs.upperBound * scale) {
                        let i = (y * width + x) * 4
                        expected.replaceSubrange(i..<i+4, with: rgba)
                    }
                }
                XCTAssertEqual(tile.rgba, expected, "Literal source-coordinate registration, overlay=\(overlay), scale=\(scale)")
            }
            let original = try await f.files.read("t037-enlargement.pdf")
            let canonical = try await f.store.snapshot(sessionID: session.sessionID)
            XCTAssertEqual(original, bytes); XCTAssertEqual(canonical, session)
        }
    }

    // T037 owner-approved additive no-AP FileAttachment display profile only.
    func testT037StaticAttachmentMarkerActualReaderPixelsSourceAndCanonicalPreserved() async throws {
        let f = try await T028TileFixture.makeCompleteness(pageCount: 4)
        addTeardownBlock { try await f.finish() }
        let bytes = Self.attachmentBytes()
        let url = f.files.url("t037-no-ap.pdf")
        try await T028TileFixture.t030Write(bytes, to: url)
        let session = try await f.reader.open(.init(id: UUID(), selectedURL: url, role: .sourceRead))
        let tile = try await f.reader.renderPage(session: session.sessionID, revision: XCTUnwrap(session.currentRevisionID),
            viewport: .init(pageID: session.pageIDs[0], pixelWidth: 300, pixelHeight: 400))
        // Literal Rect [60 80 120 140]; fixed blue inset with white center.
        // Independent expected CG document, authored by the test, has no FS,
        // annotation, AP, filename, action or payload operators.
        let expected = Self.markerOraclePDF()
        let oracle = try await T028TileFixture.oracle(expected, ordinal: 0, width: 300, height: 400)
        XCTAssertEqual(tile.rgba, oracle)
        let display = try await captureT037Display(bytes, fixture: f)
        let actualDisplayPixels = try await T028TileFixture.oracle(display, ordinal: 0, width: 300, height: 400)
        XCTAssertEqual(actualDisplayPixels, oracle, "Independent normal CG render of captured private DISPLAY bytes")
        let displayDocument = try XCTUnwrap(CGPDFDocument(CGDataProvider(data: display as CFData)!))
        let displayPage = try XCTUnwrap(displayDocument.page(at: 1)?.dictionary)
        var unexpected: CGPDFObjectRef?
        XCTAssertFalse(CGPDFDictionaryGetObject(displayPage, "Annots", &unexpected))
        XCTAssertFalse(CGPDFDictionaryGetObject(displayPage, "FS", &unexpected))
        XCTAssertNil(display.range(of: Data("INERT /JS (never executed) /Launch https://example.invalid/".utf8)))
        let captured = XCTAttachment(data: display, uniformTypeIdentifier: "com.adobe.pdf")
        captured.name = "T037-actual-private-DISPLAY-never-canonical"; captured.lifetime = .keepAlways; add(captured)
        XCTAssertNotEqual(tile.rgba, Data(repeating: 255, count: 300 * 400 * 4))
        for (name, data, type) in [("source-no-AP", bytes, "com.adobe.pdf"), ("independent-marker", expected, "com.adobe.pdf"),
                                   ("actual-marker-rgba", tile.rgba, "public.data")] {
            let evidence = XCTAttachment(data: data, uniformTypeIdentifier: type); evidence.name = "T037-" + name
            evidence.lifetime = .keepAlways; add(evidence)
        }
        let after = try await f.reader.presentationSnapshot(session: session.sessionID, revision: XCTUnwrap(session.currentRevisionID))
        XCTAssertEqual(after.readOnlyData, bytes)
        let source = try await f.files.read("t037-no-ap.pdf"); XCTAssertEqual(source, bytes)
        let canonical = try await f.store.snapshot(sessionID: session.sessionID); XCTAssertEqual(canonical, session)
    }

    func testT037AttachmentSavedAPUsesExactBBoxMatrixResourcesInsteadOfMarker() async throws {
        let f = try await T028TileFixture.makeCompleteness(pageCount: 4)
        addTeardownBlock { try await f.finish() }
        let bytes = Self.attachmentBytes(normal: "/AP << /N 8 0 R >>")
        let direct = try await f.directWire(bytes: bytes, includeText: false)
        addTeardownBlock { try await direct.close() }
        let reply = try await f.client.execute(direct.wire, credential: nil, sources: [direct.source], stages: [direct.stage])
        try reply.validate(for: direct.wire); XCTAssertNil(reply.error)
        var expected = Data(repeating: 255, count: 300 * 400 * 4)
        for y in 260..<320 { for x in 60..<120 { let i = y * 1200 + x * 4; expected.replaceSubrange(i..<i+4, with: [0, 255, 255, 255]) } }
        let pixels = try await T028TileFixture.read(direct.stage); XCTAssertEqual(pixels, expected)
        let original = try await T028TileFixture.read(direct.source); XCTAssertEqual(original, bytes)
        let display = try await captureT037Display(bytes, fixture: f)
        let actualAP = try Self.formReadback(display, overlay: true), sourceAP = try Self.formReadback(bytes, overlay: false)
        XCTAssertEqual(actualAP.bytes, sourceAP.bytes)
        XCTAssertEqual(actualAP.bbox, sourceAP.bbox); XCTAssertEqual(actualAP.matrix, sourceAP.matrix)
        XCTAssertEqual(actualAP.bbox, [10, 20, 70, 80]); XCTAssertEqual(actualAP.matrix, [0, 1, -1, 0, 80, -10])
        let rendered = try await T028TileFixture.oracle(display, ordinal: 0, width: 300, height: 400)
        XCTAssertEqual(rendered, expected, "Actual AP Form must be retained instead of using the fallback marker")
    }

    func testT037AttachmentMalformedAPExternalFSNestedActionAndOtherMissingAPTypesRefuse() async throws {
        let f = try await T028TileFixture.makeCompleteness(pageCount: 4)
        addTeardownBlock { try await f.finish() }
        let cases = [Self.attachmentBytes(normal: "/AP null"), Self.attachmentBytes(normal: "/AP << /N 42 >>"),
            Self.attachmentBytes(annotation: "/A << /S /Launch /F (never-open) >>"),
            Self.attachmentBytes(annotation: "/AA << /E << /S /JavaScript /JS (never-run) >> >>"),
            Self.attachmentBytes(fsExtra: "/A << /Next << /S /Launch >> >>"),
            Self.attachmentBytes(fs: "<< /Type /Filespec /F (outside.txt) >>"),
            Self.attachmentBytes(fsExtra: "/FS /URL"), Self.attachmentBytes(flags: 8), Self.attachmentBytes(flags: 16),
            Self.attachmentBytes(flags: 256), Self.attachmentBytes(annotation: "/Name /CustomIcon"),
            Self.attachmentBytes(subtype: "Sound"), Self.attachmentBytes(subtype: "Movie"), Self.attachmentBytes(subtype: "Unknown")]
        for bytes in cases {
            let direct = try await f.directWire(bytes: bytes, includeText: false)
            addTeardownBlock { try await direct.close() }
            let reply = try await f.client.execute(direct.wire, credential: nil, sources: [direct.source], stages: [direct.stage])
            try reply.validate(for: direct.wire); XCTAssertEqual(reply.error?.code, .unsupportedContent)
            XCTAssertNil(reply.stage); XCTAssertNil(reply.readerRender)
            XCTAssertEqual(reply.cleanup?.received, 2); XCTAssertEqual(reply.cleanup?.closed, 2)
            let empty = try await T028TileFixture.read(direct.stage); XCTAssertTrue(empty.isEmpty)
            let original = try await T028TileFixture.read(direct.source); XCTAssertEqual(original, bytes)
        }
    }

    private func captureT037Display(_ bytes: Data, fixture f: T028TileFixture) async throws -> Data {
        let direct = try await f.directWire(bytes: bytes, includeText: false)
        addTeardownBlock { try await direct.close() }
        let id = direct.wire.transport.operation.operationID
        f.client.armFoundationForQualification(.afterWrite)
        let pending = Task { try await f.client.execute(direct.wire, credential: nil, sources: [direct.source], stages: [direct.stage]) }
        do {
            var capture: Data?
            let deadline = ContinuousClock.now.advanced(by: .seconds(6))
            while ContinuousClock.now < deadline {
                if let value = try? await f.client.controlFoundationForQualification(id, action: "observe"), value.phase == .writeHeld {
                    capture = value.readerEvidence; break
                }
                await Task.yield()
            }
            _ = try await f.client.controlFoundationForQualification(id, action: "release")
            let reply = try await pending.value; try reply.validate(for: direct.wire)
            XCTAssertNil(reply.error); XCTAssertTrue(f.client.foundationDrained)
            return try XCTUnwrap(capture, "Actual bounded worker display bytes required; never substitute a producer request or test marker")
        } catch {
            _ = try? await f.client.controlFoundationForQualification(id, action: "release")
            pending.cancel(); _ = try? await pending.value; throw error
        }
    }
    private nonisolated static func formReadback(_ bytes: Data, overlay: Bool) throws -> (bytes: Data, bbox: [Double], matrix: [Double]) {
        let document = try XCTUnwrap(CGPDFDocument(CGDataProvider(data: bytes as CFData)!))
        let page = try XCTUnwrap(document.page(at: 1)?.dictionary)
        var form: CGPDFStreamRef?
        if overlay {
            var resources: CGPDFDictionaryRef?, xobjects: CGPDFDictionaryRef?
            XCTAssertTrue(CGPDFDictionaryGetDictionary(page, "Resources", &resources))
            XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(resources), "XObject", &xobjects))
            XCTAssertTrue(CGPDFDictionaryGetStream(try XCTUnwrap(xobjects), "readerAP0", &form))
        } else {
            var annots: CGPDFArrayRef?, annotation: CGPDFDictionaryRef?, ap: CGPDFDictionaryRef?
            XCTAssertTrue(CGPDFDictionaryGetArray(page, "Annots", &annots))
            XCTAssertTrue(CGPDFArrayGetDictionary(try XCTUnwrap(annots), 0, &annotation))
            XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(annotation), "AP", &ap))
            XCTAssertTrue(CGPDFDictionaryGetStream(try XCTUnwrap(ap), "N", &form))
        }
        let actual = try XCTUnwrap(form), dictionary = try XCTUnwrap(CGPDFStreamGetDictionary(actual))
        var format = CGPDFDataFormat.raw, resources: CGPDFDictionaryRef?
        XCTAssertTrue(CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources))
        XCTAssertEqual(CGPDFDictionaryGetCount(try XCTUnwrap(resources)), 0)
        func numbers(_ key: String, count: Int) throws -> [Double] {
            var values: CGPDFArrayRef?; XCTAssertTrue(CGPDFDictionaryGetArray(dictionary, key, &values))
            let array = try XCTUnwrap(values); XCTAssertEqual(CGPDFArrayGetCount(array), count)
            return try (0..<count).map { index in
                var n: CGPDFReal = 0; guard CGPDFArrayGetNumber(array, index, &n) else { throw OperationError(code: .verificationFailed) }; return Double(n)
            }
        }
        return (try XCTUnwrap(CGPDFStreamCopyData(actual, &format)) as Data, try numbers("BBox", count: 4), try numbers("Matrix", count: 6))
    }

    private nonisolated static func attachmentBytes(normal: String = "", annotation: String = "", fsExtra: String = "",
        fs: String? = nil, flags: Int = 4, subtype: String = "FileAttachment") -> Data {
        let payload = "INERT /JS (never executed) /Launch https://example.invalid/"
        let filespec = fs ?? "<< /Type /Filespec /F (inert.txt) /UF (inert.txt) /EF << /F 12 0 R >> \(fsExtra) >>"
        return T028TileFixture.readerDisplayProfileBytes(normal: normal, flags: flags, annotation: "/FS 11 0 R " + annotation,
            extraObjects: [filespec, "<< /Type /EmbeddedFile /Length \(payload.utf8.count) /Params << /Size \(payload.utf8.count) >> >>\nstream\n" + payload + "\nendstream"],
            subtype: subtype, annotationColor: "")
    }
    private nonisolated static func markerOraclePDF() -> Data {
        // 1/8..7/8 blue, 3/8..5/8 x 1/4..3/4 white, in literal source Rect.
        let content = "q 0 0 1 rg 67.5 87.5 45 45 re f 1 1 1 rg 82.5 95 15 30 re f Q\n"
        let bodies = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Count 1 /Kids [3 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Resources << >> /Contents 4 0 R >>",
            "<< /Length \(content.utf8.count) >>\nstream\n" + content + "endstream"]
        var data = Data("%PDF-1.7\n".utf8), offsets = [0]
        for (i, body) in bodies.enumerated() { offsets.append(data.count); data.append(Data("\(i+1) 0 obj\n\(body)\nendobj\n".utf8)) }
        let xref = data.count
        var tail = "xref\n0 5\n0000000000 65535 f \n"
        for offset in offsets.dropFirst() { tail += String(format: "%010d 00000 n \n", offset) }
        tail += "trailer\n<< /Size 5 /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        data.append(Data(tail.utf8)); return data
    }

    func testSignedRawTilesMatchIndependentColourRotationCropMasksAndSourceHash() async throws {
        let f = try await T028TileFixture.make(profile: .ownedNoInkLinks)
        addTeardownBlock { try await f.finish() }
        let sourceHash = f.payload.contentHash
        // Expected screen quadrants (TL, TR, BL, BR) derived from the fixture's
        // literal rectangles, crop and clockwise /Rotate, not renderer matrices.
        let expected = [[2, 3, 0, 1], [0, 2, 1, 3], [1, 0, 3, 2], [3, 1, 2, 0]]
        let colours: [[UInt8]] = [[255, 0, 0], [0, 255, 0], [0, 0, 255], [0, 0, 0]]
        for ordinal in 0..<4 {
            // Retain the original 300x400 viewport, then use each rotated crop's
            // natural dimensions and its exact 2x enlargement (no duplicate 1x).
            let sizes = ordinal % 2 == 0 ? [(300, 400), (600, 800)] : [(300, 400), (400, 300), (800, 600)]
            for (width, height) in sizes {
                let tile = try await f.render(ordinal, width: width, height: height)
                XCTAssertEqual(tile.result.ordinal, ordinal)
                XCTAssertEqual(tile.result.revision.contentHash, sourceHash)
                XCTAssertEqual(tile.rgba.count, width * height * 4)
                XCTAssertEqual(tile.result.bytesPerRow, width * 4)
                XCTAssertEqual(tile.result.pixelFormat, .premultipliedRGBA8)
                XCTAssertEqual(tile.result.geometry.mediaBox, PDFRect(x: 10, y: 20, width: 400, height: 500))
                XCTAssertEqual(tile.result.geometry.cropBox, PDFRect(x: 40, y: 60, width: 300, height: 400))
                XCTAssertEqual(tile.result.geometry.rotationDegrees, ordinal * 90)
                XCTAssertFalse(tile.result.workerOnMainThread)
                XCTAssertTrue(tile.measurements.contains { $0.phase == .decode && !$0.onMainActor && !$0.onMainThread })
                let points = [(width / 4, height / 4), (width * 3 / 4, height / 4),
                              (width / 4, height * 3 / 4), (width * 3 / 4, height * 3 / 4)]
                for (i, point) in points.enumerated() {
                    let offset = (point.1 * width + point.0) * 4
                    XCTAssertEqual(Array(tile.rgba[offset..<offset + 3]), colours[expected[ordinal][i]])
                    XCTAssertEqual(tile.rgba[offset + 3], 255)
                }
                // Every pixel also has a literal quadrant expectation. A shared CG
                // fitting mistake cannot satisfy this independently authored mask.
                XCTAssertEqual(tile.rgba, T028TileFixture.literalQuadrants(ordinal: ordinal, width: width, height: height))
                let oracle = try await T028TileFixture.oracle(f.bytes, ordinal: ordinal, width: width, height: height)
                XCTAssertEqual(tile.rgba, oracle)
            }
        }
        let current = try await f.store.snapshot(sessionID: f.session.sessionID)
        XCTAssertEqual(current, f.session)
        let unchanged = try await f.files.read("tiles.pdf")
        XCTAssertEqual(unchanged, f.bytes)
        let readback = try await f.reader.presentationSnapshot(session: f.session.sessionID,
            revision: XCTUnwrap(f.session.currentRevisionID))
        XCTAssertEqual(readback.readOnlyData, f.bytes)
        XCTAssertNil(f.reader.publicationRequiringInspection)
    }

    func testInvalidPageSizeStaleRevisionCancelledAndClosedCannotReturnTiles() async throws {
        let f = try await T028TileFixture.make(profile: .ownedNoInkLinks)
        addTeardownBlock { try await f.finish() }
        let revision = try XCTUnwrap(f.session.currentRevisionID)
        for size in [(0, 1), (1, 0), (4097, 1), (2000, 2000), (Int.max, Int.max)] {
            do {
                _ = try await f.reader.renderPage(session: f.session.sessionID, revision: revision,
                    viewport: .init(pageID: f.session.pageIDs[0], pixelWidth: size.0, pixelHeight: size.1))
                XCTFail("Invalid raster accepted")
            } catch { XCTAssertEqual((error as? OperationError)?.code, .resourceLimit) }
        }
        do {
            _ = try await f.reader.renderPage(session: f.session.sessionID, revision: revision,
                viewport: .init(pageID: PageID(rawValue: UUID()), pixelWidth: 300, pixelHeight: 400))
            XCTFail("Unknown page accepted")
        } catch { XCTAssertEqual((error as? OperationError)?.code, .revisionConflict) }
        do {
            _ = try await f.reader.renderPage(session: f.session.sessionID, revision: RevisionID(rawValue: UUID()),
                viewport: .init(pageID: f.session.pageIDs[0], pixelWidth: 300, pixelHeight: 400))
            XCTFail("Stale revision accepted")
        } catch { XCTAssertEqual((error as? OperationError)?.code, .revisionConflict) }
        let cancelled = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await f.render(0)
        }
        do { _ = try await cancelled.value; XCTFail("Cancelled raster accepted") }
        catch { XCTAssertTrue(error is CancellationError || (error as? OperationError)?.code == .cancelled) }
        _ = try await f.render(0) // A cancelled request must drain before a real fresh render.
        try await f.reader.close(session: f.session.sessionID, operationID: UUID())
        do { _ = try await f.render(0); XCTFail("Closed session accepted") }
        catch { XCTAssertEqual((error as? OperationError)?.code, .revisionConflict) }
    }

    func testSignedStageWireRejectsMixedPhaseUnknownFieldsAndReplyBindingAdversaries() async throws {
        let f = try await T028TileFixture.make(profile: .ownedNoInkLinks)
        addTeardownBlock { try await f.finish() }
        let revision = try XCTUnwrap(f.session.currentRevisionID)
        let operation = OperationRequest(operationID: UUID(), sessionID: f.session.sessionID,
            expectedRevisionID: revision, command: .reader(command: .describe), idempotencyKey: UUID())
        let source = try await f.store.openCommittedSnapshot(sessionID: f.session.sessionID,
            expectedBase: revision, operationID: operation.operationID)
        addTeardownBlock { try source.handle.close() }
        let stage = try await T028TileFixture.stage(root: f.files.root)
        addTeardownBlock { try stage.handle.close() }
        let render = ReaderRenderRequest(pageID: f.session.pageIDs[0], pixelWidth: 300, pixelHeight: 400)
        let transport = WorkerTransportRequest(schemaVersion: 1, operation: operation, sources: [source.source],
            stage: WorkerStageDescriptor(stageID: UUID(), resourceIdentifier: stage.identity, byteLimit: Int64(render.byteCount)))
        var wire = FoundationStageRequest(transport: transport, manifest: source.revision.pageManifest, phase: .readerRender)
        wire.readerRender = render
        let reply = try await f.client.execute(wire, credential: nil, sources: [source.handle], stages: [stage.handle])
        try reply.validate(for: wire)
        XCTAssertNotNil(reply.stage); XCTAssertNotNil(reply.readerRender)
        XCTAssertNil(reply.readerQuery); XCTAssertNil(reply.readerDescription); XCTAssertNil(reply.readerBookmarks)
        XCTAssertEqual(reply.cleanup?.received, 2); XCTAssertEqual(reply.cleanup?.closed, 2)
        XCTAssertLessThan(try JSONEncoder().encode(reply).count, WorkerTransportCodec.maximumWireBytes)
        let data = try await T028TileFixture.read(stage.handle)
        XCTAssertEqual(data.count, render.byteCount)
        var requestJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(wire)) as? [String: Any])
        var nested = try XCTUnwrap(requestJSON["readerRender"] as? [String: Any])
        nested["unknown"] = true; requestJSON["readerRender"] = nested
        XCTAssertThrowsError(try WorkerTransportCodec.decode(FoundationStageRequest.self, JSONSerialization.data(withJSONObject: requestJSON)))
        var mixed = FoundationStageRequest(transport: transport, manifest: wire.manifest, phase: .readerInspect)
        mixed.readerRender = render
        XCTAssertThrowsError(try mixed.validate())
        var response = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(reply)) as? [String: Any])
        for (field, value) in [("bytesPerRow", 1 as Any), ("pixelFormat", "png" as Any),
                               ("workerOnMainThread", true as Any), ("unknown", true as Any)] {
            var bad = response
            var payload = try XCTUnwrap(bad["readerRender"] as? [String: Any])
            payload[field] = value; bad["readerRender"] = payload
            XCTAssertThrowsError(try FoundationStageReply.decode(JSONSerialization.data(withJSONObject: bad), for: wire))
        }
        for key in ["operationID", "stageID"] {
            var bad = response; bad[key] = UUID().uuidString
            XCTAssertThrowsError(try FoundationStageReply.decode(JSONSerialization.data(withJSONObject: bad), for: wire))
        }
        var result = try XCTUnwrap(response["readerRender"] as? [String: Any])
        result["ordinal"] = 3; response["readerRender"] = result
        XCTAssertThrowsError(try FoundationStageReply.decode(JSONSerialization.data(withJSONObject: response), for: wire))
        var failure = reply
        failure.readerQuery = ReaderQueryResult(resultSetID: UUID(), sessionID: f.session.sessionID,
            revisionID: revision, matches: [], anchor: nil, view: .init(display: .singlePage, zoom: 1, fit: .page, appearance: .system))
        XCTAssertThrowsError(try failure.validate(for: wire))
    }
    func testSignedCopyDeniedRasterHasNoTextAndCannotBypassAuthoredPolicy() async throws {
        // Encryption uses the same literal quadrants with NO annotations. Even
        // a hidden Link still requires the protected overlay admission path.
        let f = try await T028TileFixture.make(profile: .contentOnly)
        addTeardownBlock { try await f.finish() }
        let protected = try await T028TileFixture.protectedBytes(f.bytes)
        for credential in [protected.user, protected.owner] {
            let visual = try await f.directWire(bytes: protected.bytes, includeText: false)
            addTeardownBlock { try await visual.close() }
            let reply = try await f.client.execute(visual.wire, credential: credential,
                sources: [visual.source], stages: [visual.stage])
            try reply.validate(for: visual.wire)
            XCTAssertNil(reply.error); XCTAssertNil(reply.readerRender?.visibleText)
            let inspection = try XCTUnwrap(reply.inspection)
            XCTAssertNotNil(reply.stage); XCTAssertFalse(inspection.permissions.canCopy)
            XCTAssertTrue(inspection.permissions.encrypted); XCTAssertFalse(inspection.permissions.locked)
            XCTAssertEqual(inspection.authoredPermissions & (1 << 4), 0)
            XCTAssertThrowsError(try inspection.permissions.authorize(.copy)) {
                XCTAssertEqual(($0 as? OperationError)?.code, .permissionDenied)
            }
            XCTAssertEqual(fcntl(visual.source.fileDescriptor, F_GETFL) & O_ACCMODE, O_RDONLY)
            let pixels = try await T028TileFixture.read(visual.stage)
            XCTAssertEqual(pixels, T028TileFixture.literalQuadrants(ordinal: 0, width: 300, height: 400))
            let original = try await T028TileFixture.read(visual.source); XCTAssertEqual(original, protected.bytes)
            XCTAssertEqual(reply.cleanup?.received, 2); XCTAssertEqual(reply.cleanup?.closed, 2)
            let denied = try await f.directWire(bytes: protected.bytes, includeText: true)
            addTeardownBlock { try await denied.close() }
            let refusal = try await f.client.execute(denied.wire, credential: credential,
                sources: [denied.source], stages: [denied.stage])
            try refusal.validate(for: denied.wire)
            XCTAssertEqual(refusal.error?.code, .permissionDenied)
            XCTAssertNil(refusal.readerRender); XCTAssertNil(refusal.stage); XCTAssertNotNil(refusal.cleanup)
            let empty = try await T028TileFixture.read(denied.stage)
            XCTAssertTrue(empty.isEmpty)
            let deniedSource = try await T028TileFixture.read(denied.source); XCTAssertEqual(deniedSource, protected.bytes)
            XCTAssertEqual(fcntl(denied.source.fileDescriptor, F_GETFL) & O_ACCMODE, O_RDONLY)
            XCTAssertTrue(f.client.foundationDrained)
        }
        let unchanged = try await f.files.read("tiles.pdf"); XCTAssertEqual(unchanged, f.bytes)
        let current = try await f.store.snapshot(sessionID: f.session.sessionID); XCTAssertEqual(current, f.session)
    }

    func testT037OriginalSharedLinkAliasStillRefusesWithoutStageOrSourceChange() async throws {
        // Default make()/writeFixture retains the original four-page alias of
        // object 11, absent /P and absent /Border. It is NOT a display positive.
        let f = try await T028TileFixture.make()
        addTeardownBlock { try await f.finish() }
        let direct = try await f.directWire(bytes: f.bytes, includeText: false)
        addTeardownBlock { try await direct.close() }
        let reply = try await f.client.execute(direct.wire, credential: nil, sources: [direct.source], stages: [direct.stage])
        try reply.validate(for: direct.wire)
        XCTAssertEqual(reply.error?.code, .unsupportedContent)
        XCTAssertNil(reply.readerRender); XCTAssertNil(reply.stage)
        XCTAssertEqual(reply.cleanup?.received, 2); XCTAssertEqual(reply.cleanup?.closed, 2)
        let pixels = try await T028TileFixture.read(direct.stage); XCTAssertTrue(pixels.isEmpty)
        let source = try await T028TileFixture.read(direct.source); XCTAssertEqual(source, f.bytes)
        XCTAssertEqual(fcntl(direct.source.fileDescriptor, F_GETFL) & O_ACCMODE, O_RDONLY)
        let original = try await f.files.read("tiles.pdf"); XCTAssertEqual(original, f.bytes)
        let current = try await f.store.snapshot(sessionID: f.session.sessionID); XCTAssertEqual(current, f.session)
        XCTAssertTrue(f.client.foundationDrained); XCTAssertNil(f.reader.publicationRequiringInspection)
    }

    func testT037OwnedQuadrantLinksKeepMissingBorderDefaultInk() async throws {
        let f = try await T028TileFixture.make(profile: .ownedDefaultBorderLinks)
        addTeardownBlock { try await f.finish() }
        let tile = try await f.render(0)
        let noInk = T028TileFixture.literalQuadrants(ordinal: 0, width: 300, height: 400)
        XCTAssertNotEqual(tile.rgba, noInk)
        // Same authored Link Rect [50 70 100 100], crop [40 60 340 460]:
        // screen [10 360 60 390]. Missing Border retains the existing 1pt
        // centered black stroke over red; use the established half-coverage
        // edge-pair bound, never expand tolerance or substitute CG-only pixels.
        for y in 366..<384 {
            for xs in [[9, 10], [59, 60]] {
                XCTAssertLessThanOrEqual(try XCTUnwrap(xs.map { tile.rgba[(y * 300 + $0) * 4] }.min()), 128)
                for x in xs { XCTAssertEqual(tile.rgba[(y * 300 + x) * 4 + 3], 255) }
            }
        }
        for x in 16..<54 {
            for ys in [[359, 360], [389, 390]] {
                XCTAssertLessThanOrEqual(try XCTUnwrap(ys.map { tile.rgba[($0 * 300 + x) * 4] }.min()), 128)
            }
        }
        for (x, y) in [(15, 375), (7, 375), (63, 375), (35, 355), (35, 395)] {
            let offset = (y * 300 + x) * 4
            XCTAssertEqual(Array(tile.rgba[offset..<offset + 4]), [255, 0, 0, 255])
        }
        let source = try await f.files.read("tiles.pdf"); XCTAssertEqual(source, f.bytes)
        let current = try await f.store.snapshot(sessionID: f.session.sessionID); XCTAssertEqual(current, f.session)
        XCTAssertNil(f.reader.publicationRequiringInspection)
    }

    func testT037EncryptedVisibleQuadrantLinkOverlayRefusesAndCopyPolicyPrecedesProfile() async throws {
        let f = try await T028TileFixture.make(profile: .ownedDefaultBorderLinks)
        addTeardownBlock { try await f.finish() }
        // Page-owned visible Links are valid plaintext inputs, but the existing
        // display overlay is unsupported for encryption. Do not hide the Link
        // or decrypt/rewrite it to make the content-only positive succeed.
        let protected = try await T028TileFixture.protectedBytes(f.bytes)
        for credential in [protected.user, protected.owner] {
            for includeText in [false, true] {
                let direct = try await f.directWire(bytes: protected.bytes, includeText: includeText)
                addTeardownBlock { try await direct.close() }
                let reply = try await f.client.execute(direct.wire, credential: credential,
                    sources: [direct.source], stages: [direct.stage])
                try reply.validate(for: direct.wire)
                XCTAssertEqual(reply.error?.code, includeText ? .permissionDenied : .unsupportedContent)
                XCTAssertNil(reply.readerRender); XCTAssertNil(reply.stage)
                XCTAssertEqual(reply.cleanup?.received, 2); XCTAssertEqual(reply.cleanup?.closed, 2)
                let pixels = try await T028TileFixture.read(direct.stage); XCTAssertTrue(pixels.isEmpty)
                let source = try await T028TileFixture.read(direct.source); XCTAssertEqual(source, protected.bytes)
                XCTAssertEqual(fcntl(direct.source.fileDescriptor, F_GETFL) & O_ACCMODE, O_RDONLY)
                XCTAssertTrue(f.client.foundationDrained)
            }
        }
        let source = try await f.files.read("tiles.pdf"); XCTAssertEqual(source, f.bytes)
        let current = try await f.store.snapshot(sessionID: f.session.sessionID); XCTAssertEqual(current, f.session)
        XCTAssertNil(f.reader.publicationRequiringInspection)
    }

    func testSignedNativeCancellationDrainsRasterDescriptorsBeforeFreshProductionRender() async throws {
        let f = try await T028TileFixture.make(profile: .ownedNoInkLinks)
        addTeardownBlock { try await f.finish() }
        let direct = try await f.directWire(bytes: f.bytes, includeText: false)
        addTeardownBlock { try await direct.close() }
        let id = direct.wire.transport.operation.operationID
        f.client.armFoundationForQualification(.nativeEntered)
        let pending = Task { @MainActor in
            try await f.client.execute(direct.wire, credential: nil, sources: [direct.source], stages: [direct.stage])
        }
        do {
            var held = false
            let deadline = ContinuousClock.now.advanced(by: .seconds(6))
            while ContinuousClock.now < deadline {
                do {
                    if let observed = try await f.client.controlFoundationForQualification(id, action: "observe"), observed.phase == .nativeHeld {
                        held = true; XCTAssertTrue(observed.nativeEntered); XCTAssertFalse(observed.wrote); break
                    }
                } catch let error as OperationError where error.code == .resourceLimit { }
                await Task.yield()
            }
            XCTAssertTrue(held)
            _ = try await f.client.controlFoundationForQualification(id, action: "cancel")
            try await release(f.client, id)
            let reply = try await pending.value
            try reply.validate(for: direct.wire)
            XCTAssertEqual(reply.error?.code, .cancelled); XCTAssertNil(reply.stage); XCTAssertNil(reply.readerRender)
            XCTAssertEqual(reply.cleanup?.received, 2); XCTAssertEqual(reply.cleanup?.closed, 2)
            XCTAssertTrue(f.client.foundationDrained)
            let fresh = try await f.render(1)
            XCTAssertEqual(fresh.result.ordinal, 1)
            let empty = try await T028TileFixture.read(direct.stage)
            XCTAssertTrue(empty.isEmpty)
        } catch {
            try? await release(f.client, id)
            pending.cancel(); _ = try? await pending.value
            throw error
        }
    }

    func testRequestedVisiblePageTextIsAuthorizedAndBoundedOnTheSignedWorker() async throws {
        let f = try await T028TileFixture.make()
        addTeardownBlock { try await f.finish() }
        let ordinary = try await f.reader.open(.init(id: UUID(), selectedURL: f.files.url("a.pdf"), role: .sourceRead))
        let revision = try XCTUnwrap(ordinary.currentRevisionID)
        let text = try await f.reader.renderPage(session: ordinary.sessionID, revision: revision,
            viewport: .init(pageID: ordinary.pageIDs[0], pixelWidth: 300, pixelHeight: 400, includeText: true))
        XCTAssertTrue(text.result.visibleText?.contains("ordinary literal phrase") == true)
        XCTAssertLessThanOrEqual(try XCTUnwrap(text.result.visibleText).utf8.count, 65_536)
        let noText = try await f.reader.renderPage(session: ordinary.sessionID, revision: revision,
            viewport: .init(pageID: ordinary.pageIDs[0], pixelWidth: 300, pixelHeight: 400, includeText: false))
        XCTAssertNil(noText.result.visibleText)
    }

    func testRepeatedProductionTilesConsumeCompletedSchedulerValues() async throws {
        let f = try await T028TileFixture.make(profile: .ownedNoInkLinks)
        addTeardownBlock { try await f.finish() }
        // Existing scheduler history retains at most 128 operations. Render
        // values must be consumed, including terminal events containing RGBA.
        for index in 0..<130 {
            let tile = try await f.render(index % 4, width: 8, height: 8)
            XCTAssertEqual(tile.rgba.count, 256)
        }
        let current = try await f.store.snapshot(sessionID: f.session.sessionID)
        XCTAssertEqual(current, f.session)
    }

    func testSignedSavedAnnotationAndWidgetAppearancesMatchLiteralPixelsAndCGOnlyCanary() async throws {
        let f = try await T028TileFixture.makeCompleteness()
        addTeardownBlock { try await f.finish() }
        print(try await T028TileFixture.sourceTransformEvidence(f.bytes))
        let offBytes = try await T028TileFixture.writeCompletenessFixture(f.files.url("completeness-off.pdf"),
            pageCount: 8, appearances: false)
        let baseline = try await f.reader.open(.init(id: UUID(), selectedURL: f.files.url("completeness-off.pdf"), role: .sourceRead))
        // Authored crop [40 60 340 460]. The magenta square's center is
        // (100,130), cyan widget's (280,380). In the retained 300x400 viewport,
        // quarter-turns scale X by 3/4 and Y by 4/3 after rotating the literal
        // crop. These masks follow those source coordinates, not old centered
        // point-sized CG fitting or captured production pixels.
        let square = [(60, 330), (52, 80), (240, 70), (247, 320)]
        let widget = [(240, 80), (240, 320), (60, 320), (60, 80)]
        // Strict interior rectangle masks, with only two pixels off each AP
        // edge to avoid testing antialiasing rather than saved appearance ink.
        let squareMasks = [(32, 302, 88, 358), (32, 42, 73, 118), (212, 42, 268, 98), (227, 282, 268, 358)]
        let widgetMasks = [(212, 52, 268, 108), (220, 282, 260, 358), (32, 292, 88, 348), (40, 42, 80, 118)]
        for ordinal in 0..<4 {
            let tile = try await f.render(ordinal)
            let rasterEvidence = XCTAttachment(data: tile.rgba, uniformTypeIdentifier: "public.data")
            rasterEvidence.name = "saved-ap-raw-rgba-300x400-ordinal-\(ordinal)"
            rasterEvidence.lifetime = .keepAlways; add(rasterEvidence)
            let plain = try await f.reader.renderPage(session: baseline.sessionID,
                revision: XCTUnwrap(baseline.currentRevisionID), viewport: .init(pageID: baseline.pageIDs[ordinal],
                    pixelWidth: 300, pixelHeight: 400))
            let cgOnly = try await T028TileFixture.oracle(f.bytes, ordinal: ordinal, width: 300, height: 400)
            for (point, expected) in [(square[ordinal], [UInt8(255), 0, 255, 255]),
                                      (widget[ordinal], [UInt8(0), 255, 255, 255])] {
                let offset = point.1 * 1200 + point.0 * 4
                XCTAssertEqual(Array(tile.rgba[offset..<offset + 4]), expected)
                XCTAssertEqual(Array(plain.rgba[offset..<offset + 4]), [255, 255, 255, 255])
                XCTAssertEqual(Array(cgOnly[offset..<offset + 4]), [255, 255, 255, 255])
            }
            for (mask, color) in [(squareMasks[ordinal], [UInt8(255), 0, 255, 255]),
                                  (widgetMasks[ordinal], [UInt8(0), 255, 255, 255])] {
                var actual = Data(), expected = Data(), off = Data(), cg = Data()
                for y in mask.1..<mask.3 {
                    let start = y * 1200 + mask.0 * 4, end = y * 1200 + mask.2 * 4
                    actual.append(tile.rgba[start..<end]); off.append(plain.rgba[start..<end]); cg.append(cgOnly[start..<end])
                    for _ in mask.0..<mask.2 { expected.append(contentsOf: color) }
                }
                XCTAssertEqual(actual, expected)
                XCTAssertEqual(off, Data(repeating: 255, count: expected.count))
                XCTAssertEqual(cg, off)
            }
            XCTAssertNotEqual(tile.rgba, cgOnly) // old content-only renderer would be RED (UNRUN)
            XCTAssertEqual(plain.rgba, cgOnly)
            // Hidden yellow appearance must not be drawn. The center is also
            // unchanged by all quarter turns, so this is a literal off-canary.
            let center = 200 * 1200 + 150 * 4
            XCTAssertEqual(Array(tile.rgba[center..<center + 4]), [255, 255, 255, 255])
            XCTAssertNil(tile.result.visibleText)
            XCTAssertEqual(tile.result.revision.contentHash, f.payload.contentHash)
            XCTAssertEqual(tile.result.request.pageID, f.session.pageIDs[ordinal])
            XCTAssertFalse(tile.result.workerOnMainThread)
        }
        let current = try await f.store.snapshot(sessionID: f.session.sessionID)
        XCTAssertEqual(current, f.session) // includes revision and full manifest
        let bytes = try await f.files.read("completeness.pdf")
        XCTAssertEqual(bytes, f.bytes)
        let offUnchanged = try await f.files.read("completeness-off.pdf")
        XCTAssertEqual(offUnchanged, offBytes)
        let offSession = try await f.store.snapshot(sessionID: baseline.sessionID)
        XCTAssertEqual(offSession, baseline)
        XCTAssertNil(f.reader.publicationRequiringInspection)
    }

    func testT037NonzeroCropQuarterTurnsRegisterSavedAPAtNaturalSizeAndTwoTimes() async throws {
        let f = try await T028TileFixture.makeCompleteness(pageCount: 4)
        addTeardownBlock { try await f.finish() }
        let offBytes = try await T028TileFixture.writeCompletenessFixture(f.files.url("t037-rotation-off.pdf"),
            pageCount: 4, appearances: false)
        let baseline = try await f.reader.open(.init(id: UUID(), selectedURL: f.files.url("t037-rotation-off.pdf"), role: .sourceRead))
        // Literal crop-relative SCREEN rectangles at natural dimensions:
        // r0: (x-40,460-y); r90: (y-60,x-40);
        // r180: (340-x,y-60); r270: (460-y,340-x).
        // Apply those identities to authored Square [70 100 130 160] and
        // Widget [250 350 310 410]. No CG/production transform supplies masks.
        let squares = [(30, 300, 90, 360), (40, 30, 100, 90), (210, 40, 270, 100), (300, 210, 360, 270)]
        let widgets = [(210, 50, 270, 110), (290, 210, 350, 270), (30, 290, 90, 350), (50, 30, 110, 90)]
        for ordinal in 0..<4 {
            for scale in [1, 2] {
                let width = (ordinal % 2 == 0 ? 300 : 400) * scale
                let height = (ordinal % 2 == 0 ? 400 : 300) * scale
                let tile = try await f.render(ordinal, width: width, height: height)
                let plain = try await f.reader.renderPage(session: baseline.sessionID,
                    revision: XCTUnwrap(baseline.currentRevisionID), viewport: .init(pageID: baseline.pageIDs[ordinal],
                        pixelWidth: width, pixelHeight: height))
                let cgOnly = try await T028TileFixture.oracle(f.bytes, ordinal: ordinal, width: width, height: height)
                let white = Data(repeating: 255, count: width * height * 4)
                var expected = white
                for (rect, color) in [(squares[ordinal], [UInt8(255), 0, 255, 255]),
                                      (widgets[ordinal], [UInt8(0), 255, 255, 255])] {
                    for y in (rect.1 * scale)..<(rect.3 * scale) {
                        for x in (rect.0 * scale)..<(rect.2 * scale) {
                            let start = (y * width + x) * 4
                            expected.replaceSubrange(start..<start + 4, with: color)
                        }
                    }
                }
                XCTAssertEqual(tile.rgba, expected, "Full literal saved AP mask r=\(ordinal * 90), scale=\(scale)")
                XCTAssertEqual(plain.rgba, white); XCTAssertEqual(cgOnly, white)
                XCTAssertNotEqual(tile.rgba, cgOnly)
                XCTAssertEqual(tile.result.geometry.mediaBox, PDFRect(x: 10, y: 20, width: 400, height: 500))
                XCTAssertEqual(tile.result.geometry.cropBox, PDFRect(x: 40, y: 60, width: 300, height: 400))
                XCTAssertEqual(tile.result.geometry.rotationDegrees, ordinal * 90)
                XCTAssertEqual(tile.result.revision.contentHash, f.payload.contentHash)
                XCTAssertFalse(tile.result.workerOnMainThread); XCTAssertNil(tile.result.visibleText)
            }
        }
        let payload = try await f.reader.presentationSnapshot(session: f.session.sessionID,
            revision: XCTUnwrap(f.session.currentRevisionID))
        XCTAssertEqual(payload.readOnlyData, f.bytes)
        let source = try await f.files.read("completeness.pdf"); XCTAssertEqual(source, f.bytes)
        let off = try await f.files.read("t037-rotation-off.pdf"); XCTAssertEqual(off, offBytes)
        let current = try await f.store.snapshot(sessionID: f.session.sessionID); XCTAssertEqual(current, f.session)
        let offCurrent = try await f.store.snapshot(sessionID: baseline.sessionID); XCTAssertEqual(offCurrent, baseline)
        XCTAssertNil(f.reader.publicationRequiringInspection)
    }

    // Additive admitted-profile control. Does not replace or weaken the
    // cropped/rotated contradictory-widget positive gate above.
    func testSignedExistingAdapterPlaintextSquareOverlayPreservesCGBaseAndSource() async throws {
        let f = try await T028TileFixture.makeCompleteness(pageCount: 4)
        addTeardownBlock { try await f.finish() }
        let bytes = try await T028TileFixture.writeAdapterSquareFixture(f.files.url("adapter-square.pdf"))
        let direct = try await f.directWire(bytes: bytes, includeText: false)
        addTeardownBlock { try await direct.close() }
        let reply = try await f.client.execute(direct.wire, credential: nil,
            sources: [direct.source], stages: [direct.stage])
        try reply.validate(for: direct.wire)
        XCTAssertNil(reply.error); XCTAssertNotNil(reply.stage)
        let result = try XCTUnwrap(reply.readerRender)
        XCTAssertNil(result.visibleText); XCTAssertFalse(result.workerOnMainThread)
        XCTAssertEqual(result.revision, direct.wire.transport.sources[0].revision)
        var expected = try await T028TileFixture.oracle(bytes, ordinal: 0, width: 300, height: 400)
        // Authored AP rectangle [60 80 120 140] in a 300x400 zero-origin page.
        // Full-image comparison also preserves original blue ink and proves
        // the hidden yellow AP never paints, with no producer exclusions.
        for y in 260..<320 {
            for x in 60..<120 {
                let offset = y * 1200 + x * 4
                expected.replaceSubrange(offset..<offset + 4, with: [255, 0, 255, 255])
            }
        }
        let pixels = try await T028TileFixture.read(direct.stage)
        XCTAssertEqual(pixels, expected)
        XCTAssertEqual(reply.cleanup?.received, 2); XCTAssertEqual(reply.cleanup?.closed, 2)
        let original = try await T028TileFixture.read(direct.source)
        XCTAssertEqual(original, bytes)
        let onDisk = try await f.files.read("adapter-square.pdf")
        XCTAssertEqual(onDisk, bytes)
        let current = try await f.store.snapshot(sessionID: f.session.sessionID)
        XCTAssertEqual(current, f.session)
        XCTAssertNil(f.reader.publicationRequiringInspection)
    }

    func testSignedMissingSquareAppearanceRefusesWithoutStageOrSourceChanges() async throws {
        let f = try await T028TileFixture.makeCompleteness(pageCount: 4)
        addTeardownBlock { try await f.finish() }
        let bytes = try await T028TileFixture.writeAdapterSquareFixture(f.files.url("missing-square-ap.pdf"), savedAppearance: false)
        let direct = try await f.directWire(bytes: bytes, includeText: false)
        addTeardownBlock { try await direct.close() }
        let reply = try await f.client.execute(direct.wire, credential: nil,
            sources: [direct.source], stages: [direct.stage])
        try reply.validate(for: direct.wire)
        XCTAssertEqual(reply.error?.code, .unsupportedContent)
        XCTAssertNil(reply.readerRender); XCTAssertNil(reply.stage)
        XCTAssertEqual(reply.cleanup?.received, 2); XCTAssertEqual(reply.cleanup?.closed, 2)
        let pixels = try await T028TileFixture.read(direct.stage)
        XCTAssertTrue(pixels.isEmpty)
        let original = try await T028TileFixture.read(direct.source)
        XCTAssertEqual(original, bytes)
    }

    func testSignedProtectedSavedAppearancesRefuseWithoutPixelsAndCopyPolicyPrecedesProfile() async throws {
        let f = try await T028TileFixture.makeCompleteness(pageCount: 4)
        addTeardownBlock { try await f.finish() }
        let protected = try await T028TileFixture.protectedBytes(f.bytes)
        for credential in [protected.user, protected.owner] {
            let direct = try await f.directWire(bytes: protected.bytes, includeText: false)
            addTeardownBlock { try await direct.close() }
            let reply = try await f.client.execute(direct.wire, credential: credential,
                sources: [direct.source], stages: [direct.stage])
            try reply.validate(for: direct.wire)
            XCTAssertEqual(reply.error?.code, .unsupportedContent)
            XCTAssertNil(reply.readerRender); XCTAssertNil(reply.stage)
            XCTAssertNotNil(reply.cleanup)
            XCTAssertEqual(reply.cleanup?.received, 2); XCTAssertEqual(reply.cleanup?.closed, 2)
            let source = try await T028TileFixture.read(direct.source)
            XCTAssertEqual(source, protected.bytes)
            let pixels = try await T028TileFixture.read(direct.stage)
            XCTAssertTrue(pixels.isEmpty)
            let denied = try await f.directWire(bytes: protected.bytes, includeText: true)
            addTeardownBlock { try await denied.close() }
            let refusal = try await f.client.execute(denied.wire, credential: credential,
                sources: [denied.source], stages: [denied.stage])
            try refusal.validate(for: denied.wire)
            XCTAssertEqual(refusal.error?.code, .permissionDenied)
            XCTAssertNil(refusal.readerRender); XCTAssertNil(refusal.stage)
            XCTAssertEqual(refusal.cleanup?.received, 2); XCTAssertEqual(refusal.cleanup?.closed, 2)
            let deniedOriginal = try await T028TileFixture.read(denied.source)
            XCTAssertEqual(deniedOriginal, protected.bytes)
            let empty = try await T028TileFixture.read(denied.stage)
            XCTAssertTrue(empty.isEmpty)
        }
    }

    // Additive production-path gates; no DEBUG provider or T017 entrypoint.
    func testProductionReaderDisplayStateSelectionAndNonPrintLiteralMaskPreserveSource() async throws {
        let f = try await T028TileFixture.makeCompleteness(pageCount: 4)
        addTeardownBlock { try await f.finish() }
        for flags in [0, 64 | 128 | 512] { // Print absent; ReadOnly/Locked do not hide ink
            let bytes = T028TileFixture.readerDisplayProfileBytes(
                normal: "/AP << /N << /Saved 8 0 R /Other 9 0 R >> >> /AS /Saved", flags: flags)
            let direct = try await f.directWire(bytes: bytes, includeText: false)
            addTeardownBlock { try await direct.close() }
            let reply = try await f.client.execute(direct.wire, credential: nil,
                sources: [direct.source], stages: [direct.stage])
            try reply.validate(for: direct.wire)
            XCTAssertNil(reply.error); XCTAssertNotNil(reply.readerRender); XCTAssertNotNil(reply.stage)
            XCTAssertFalse(try XCTUnwrap(reply.readerRender).workerOnMainThread)
            var expected = Data(repeating: 255, count: 300 * 400 * 4)
            // AP BBox has offset and a quarter-turn Matrix. Literal outer Rect
            // is [60 80 120 140]; the selected saved stream is cyan, never /C green.
            for y in 260..<320 {
                for x in 60..<120 {
                    let start = y * 1200 + x * 4
                    expected.replaceSubrange(start..<start + 4, with: [0, 255, 255, 255])
                }
            }
            let pixels = try await T028TileFixture.read(direct.stage)
            XCTAssertEqual(pixels, expected)
            let original = try await T028TileFixture.read(direct.source)
            XCTAssertEqual(original, bytes)
            XCTAssertEqual(reply.readerRender?.revision, direct.wire.transport.sources[0].revision)
        }
        XCTAssertNil(f.reader.publicationRequiringInspection)
    }

    func testProductionReaderDisplayHiddenAndNoViewHaveNoOverlayInk() async throws {
        let f = try await T028TileFixture.makeCompleteness(pageCount: 4)
        addTeardownBlock { try await f.finish() }
        for flags in [2, 32] {
            // Hidden/no-view annotations need no AP and do not trigger fallback ink.
            let bytes = T028TileFixture.readerDisplayProfileBytes(normal: "", flags: flags)
            let direct = try await f.directWire(bytes: bytes, includeText: false)
            addTeardownBlock { try await direct.close() }
            let reply = try await f.client.execute(direct.wire, credential: nil,
                sources: [direct.source], stages: [direct.stage])
            try reply.validate(for: direct.wire)
            XCTAssertNil(reply.error); XCTAssertNotNil(reply.stage)
            let pixels = try await T028TileFixture.read(direct.stage)
            XCTAssertEqual(pixels, Data(repeating: 255, count: 300 * 400 * 4))
            let original = try await T028TileFixture.read(direct.source)
            XCTAssertEqual(original, bytes)
        }
    }

    func testT030StandardSquareInvisibleFlagPreservesSavedInkOrRefusesMissingAppearance() async throws {
        let f = try await T028TileFixture.makeCompleteness(pageCount: 4)
        addTeardownBlock { try await f.finish() }
        for normal in ["", "/AP << /N 8 0 R >>"] {
            let bytes = T028TileFixture.readerDisplayProfileBytes(normal: normal, flags: 1)
            let direct = try await f.directWire(bytes: bytes, includeText: false)
            addTeardownBlock { try await direct.close() }
            let reply = try await f.client.execute(direct.wire, credential: nil,
                sources: [direct.source], stages: [direct.stage])
            try reply.validate(for: direct.wire)
            if normal.isEmpty {
                // Standard Square is not hidden by Invisible. General missing-
                // AP regeneration is deferred, so refuse rather than lose ink.
                XCTAssertEqual(reply.error?.code, .unsupportedContent)
                XCTAssertNil(reply.stage)
            } else {
                XCTAssertNil(reply.error); XCTAssertNotNil(reply.stage)
                var expected = Data(repeating: 255, count: 300 * 400 * 4)
                for y in 260..<320 { for x in 60..<120 {
                    let start = y * 1200 + x * 4
                    expected.replaceSubrange(start..<start + 4, with: [0, 255, 255, 255])
                } }
                let pixels = try await T028TileFixture.read(direct.stage)
                XCTAssertEqual(pixels, expected, "F=1 cannot silently hide standard saved Square ink")
            }
            let original = try await T028TileFixture.read(direct.source)
            XCTAssertEqual(original, bytes)
        }
    }

    func testProductionReaderDisplayMissingAmbiguousStateAliasesAndUnsafeResourcesRefuse() async throws {
        let f = try await T028TileFixture.makeCompleteness(pageCount: 4)
        addTeardownBlock { try await f.finish() }
        let cases = [
            T028TileFixture.readerDisplayProfileBytes(normal: ""),
            T028TileFixture.readerDisplayProfileBytes(normal: "/AP << /N << /Saved 8 0 R /Other 9 0 R >> >>"),
            T028TileFixture.readerDisplayProfileBytes(normal: "/AP << /N << /Saved 8 0 R >> >> /AS /Missing"),
            T028TileFixture.readerDisplayProfileBytes(normal: "/AP << /N << /Saved 42 >> >> /AS /Saved"),
            T028TileFixture.readerDisplayProfileBytes(duplicate: true),
            T028TileFixture.readerDisplayProfileBytes(resource: "/Unsafe 3 0 R"), // foreign page
            T028TileFixture.readerDisplayProfileBytes(resource: "/XObject << /Self 8 0 R >>"),
            T028TileFixture.readerDisplayProfileBytes(resource: "/AA << /S /JavaScript /JS (never evaluated) >>"),
            T028TileFixture.readerDisplayProfileBytes(needsAppearances: true)
        ]
        for bytes in cases {
            let direct = try await f.directWire(bytes: bytes, includeText: false)
            addTeardownBlock { try await direct.close() }
            let reply = try await f.client.execute(direct.wire, credential: nil,
                sources: [direct.source], stages: [direct.stage])
            try reply.validate(for: direct.wire)
            XCTAssertEqual(reply.error?.code, .unsupportedContent)
            XCTAssertNil(reply.readerRender); XCTAssertNil(reply.stage)
            let pixels = try await T028TileFixture.read(direct.stage)
            XCTAssertTrue(pixels.isEmpty)
            let original = try await T028TileFixture.read(direct.source)
            XCTAssertEqual(original, bytes)
        }
        XCTAssertNil(f.reader.publicationRequiringInspection)
    }

    func testSignedReaderDisplayCatalogAndAnnotationOptionalContentRefuse() async throws {
        // Object 11 is a real OCG, explicitly OFF in the source default config.
        let off = "/OCProperties << /OCGs [11 0 R] /D << /BaseState /ON /OFF [11 0 R] >> >>"
        try await assertOptionalContentRefusals([
            T028TileFixture.readerDisplayProfileBytes(normal: "/AP << /N 9 0 R >>", catalog: off,
                annotation: "/OC 11 0 R", extraObjects: T028TileFixture.optionalContentObjects),
            T028TileFixture.readerDisplayProfileBytes(catalog: off,
                extraObjects: T028TileFixture.optionalContentObjects),
            T028TileFixture.readerDisplayProfileBytes(catalog: "/OCProperties null"),
            // No catalog gate can mask these annotation refusals.
            T028TileFixture.readerDisplayProfileBytes(normal: "/AP << /N 9 0 R >>",
                annotation: "/OC 11 0 R", extraObjects: T028TileFixture.optionalContentObjects),
            T028TileFixture.readerDisplayProfileBytes(annotation: "/OC null"),
            T028TileFixture.readerDisplayProfileBytes(normal: "", flags: 2,
                annotation: "/OC 11 0 R", extraObjects: T028TileFixture.optionalContentObjects)
        ])
    }

    func testSignedReaderDisplayAppearanceOptionalContentClosureRefusesWithoutCatalog() async throws {
        // Every case has no catalog OCProperties and no annotation OC. Exercise
        // the AP stream dictionary, resources, and a nested Form XObject.
        var cases = [Data]()
        for dependency in ["11 0 R", "12 0 R"] { // OCG and OCMD
            cases.append(T028TileFixture.readerDisplayProfileBytes(appearance: "/OC \(dependency)",
                extraObjects: T028TileFixture.optionalContentObjects))
            cases.append(T028TileFixture.readerDisplayProfileBytes(resource: "/Properties << /Layer \(dependency) >>",
                extraObjects: T028TileFixture.optionalContentObjects))
        }
        cases.append(T028TileFixture.readerDisplayProfileBytes(appearance: "/OC null"))
        cases.append(T028TileFixture.readerDisplayProfileBytes(resource: "/XObject << /Nested 13 0 R >>",
            extraObjects: T028TileFixture.optionalContentObjects))
        cases.append(T028TileFixture.readerDisplayProfileBytes(resource: "/Properties << /Dependency << /OCProperties null >> >>"))
        try await assertOptionalContentRefusals(cases)
    }

    private func assertOptionalContentRefusals(_ cases: [Data]) async throws {
        let f = try await T028TileFixture.makeCompleteness(pageCount: 4)
        addTeardownBlock { try await f.finish() }
        for bytes in cases {
            let count = try await T028TileFixture.optionalContentPageCount(bytes)
            XCTAssertEqual(count, 4) // Actual source CG read; matches the direct wire manifest.
            let direct = try await f.directWire(bytes: bytes, includeText: false)
            addTeardownBlock { try await direct.close() }
            let reply = try await f.client.execute(direct.wire, credential: nil,
                sources: [direct.source], stages: [direct.stage])
            try reply.validate(for: direct.wire)
            XCTAssertEqual(reply.error?.code, .unsupportedContent)
            XCTAssertNil(reply.readerRender); XCTAssertNil(reply.stage)
            XCTAssertNil(reply.readerQuery); XCTAssertNil(reply.readerDescription); XCTAssertNil(reply.readerBookmarks)
            XCTAssertEqual(reply.cleanup?.received, 2); XCTAssertEqual(reply.cleanup?.closed, 2)
            let staged = try await T028TileFixture.read(direct.stage)
            XCTAssertTrue(staged.isEmpty)
            let original = try await T028TileFixture.read(direct.source)
            XCTAssertEqual(original, bytes)
            let current = try await f.store.snapshot(sessionID: f.session.sessionID)
            XCTAssertEqual(current, f.session) // Includes currentRevisionID and page manifest.
        }
        let canonicalSource = try await f.files.read("completeness.pdf")
        XCTAssertEqual(canonicalSource, f.bytes)
        XCTAssertNil(f.reader.publicationRequiringInspection)
    }

    private func release(_ client: DocumentWorkerClient, _ id: UUID) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        repeat {
            do { _ = try await client.controlFoundationForQualification(id, action: "release"); return }
            catch let error as OperationError where error.code == .resourceLimit { }
            await Task.yield()
        } while ContinuousClock.now < deadline
        throw OperationError(code: .verificationFailed)
    }

    // T030 source-only extensions. Literal masks below are authored independently
    // of the display adapter; neither a refusal nor CG's content-only raster is a positive.
    func testT030SignedClosedPopupKeepsExactNoteAndStampAppearancePixels() async throws {
        let f = try await T028TileFixture.make()
        addTeardownBlock { try await f.finish() }
        for popup in [false, true] {
            let bytes = T028TileFixture.t030ProfileBytes(popup: popup)
            let name = "closed-popup-\(popup).pdf"
            try await T028TileFixture.t030Write(bytes, to: f.files.url(name))
            let session = try await f.reader.open(.init(id: UUID(), selectedURL: f.files.url(name), role: .sourceRead))
            let revision = try XCTUnwrap(session.currentRevisionID)
            let before = try await f.reader.presentationSnapshot(session: session.sessionID, revision: revision)
            XCTAssertEqual(before.readOnlyData, bytes)
            let tile = try await f.reader.renderPage(session: session.sessionID, revision: revision,
                viewport: .init(pageID: session.pageIDs[0], pixelWidth: 300, pixelHeight: 400))
            let pixels = tile.rgba
            var expected = Data(repeating: 255, count: 300 * 400 * 4)
            // Note AP is cyan despite /C red, stamp AP magenta despite /C green.
            for (rect, color) in [((20, 360, 40, 380), [UInt8(0), 255, 255, 255]),
                                  ((160, 200, 200, 220), [UInt8(255), 0, 255, 255])] {
                for y in rect.1..<rect.3 {
                    for x in rect.0..<rect.2 {
                        let start = y * 1200 + x * 4
                        expected.replaceSubrange(start..<start + 4, with: color)
                    }
                }
            }
            XCTAssertEqual(pixels, expected, "Closed Popup must add no paint or regenerate parent AP")
            let source = try await f.files.read(name)
            XCTAssertEqual(source, bytes)
            let canonical = try await f.store.snapshot(sessionID: session.sessionID)
            XCTAssertEqual(canonical, session)
            let after = try await f.reader.presentationSnapshot(session: session.sessionID, revision: revision)
            XCTAssertEqual(after.readOnlyData, bytes); XCTAssertEqual(after.contentHash, before.contentHash)
        }
    }

    func testT030SignedStaticLinkBorderAndBSSolidColourHaveIndependentPixels() async throws {
        let f = try await T028TileFixture.make()
        addTeardownBlock { try await f.finish() }
        for (style, color, width, flags) in [("/Border [0 0 4]", [UInt8(0), 0, 0, 255], 4, "0"),
            ("/BS << /W 4 /S /S >> /C [1 0 0]", [UInt8(255), 0, 0, 255], 4, "0"),
            ("/Border [0 0 1]", [UInt8(0), 0, 0, 255], 1, "0"),
            ("", [UInt8(0), 0, 0, 255], 1, "0"),
            ("/Border [0 0 4]", [UInt8(0), 0, 0, 255], 4, "1")] {
            // PDF 1.7 Table 164 defaults missing Border/BS to [0 0 1].
            // Table 165's Invisible bit does not hide a standard Link.
            let bytes = T028TileFixture.t030ProfileBytes(link: style, linkFlags: flags)
            let name = "static-link-" + UUID().uuidString + ".pdf"
            try await T028TileFixture.t030Write(bytes, to: f.files.url(name))
            let session = try await f.reader.open(.init(id: UUID(), selectedURL: f.files.url(name), role: .sourceRead))
            let revision = try XCTUnwrap(session.currentRevisionID)
            let before = try await f.reader.presentationSnapshot(session: session.sessionID, revision: revision)
            XCTAssertEqual(before.readOnlyData, bytes)
            let tile = try await f.reader.renderPage(session: session.sessionID, revision: revision,
                viewport: .init(pageID: session.pageIDs[0], pixelWidth: 300, pixelHeight: 400))
            // Literal Rect [60 80 120 140], 4pt solid border; samples are inside
            // the border and away from corners/antialias edges. Interior is empty.
            if width == 4 {
                // Long independent strips require complete sides, independently
                // of producer geometry and away from antialiasing/corner pixels.
                // Pinned independent Poppler source calibration for widths
                // 2/4/6 proves centered stroke placement. These samples reject
                // both an inset/thin stroke and an overwide stroke, not merely
                // the presence of some ink near each side.
                for y in 266..<314 {
                    for x in [59, 60, 61, 118, 119, 120] {
                        let start = y * 1200 + x * 4
                        XCTAssertEqual(Array(tile.rgba[start..<start + 4]), color)
                    }
                    let start = y * 1200 + 63 * 4, end = y * 1200 + 117 * 4
                    XCTAssertEqual(tile.rgba.subdata(in: start..<end), Data(repeating: 255, count: end - start))
                    for x in [57, 62, 117, 122] {
                        let clear = y * 1200 + x * 4
                        XCTAssertEqual(Array(tile.rgba[clear..<clear + 4]), [255, 255, 255, 255])
                    }
                }
                for y in [259, 260, 319, 320] {
                    for x in 66..<114 {
                        let start = y * 1200 + x * 4
                        XCTAssertEqual(Array(tile.rgba[start..<start + 4]), color)
                    }
                }
            } else {
                // The representative profile's exact [0 0 1] has at least half
                // black coverage at the edge pixel, regardless of stroke phase.
                // Bound the literal coverage instead of copying producer pixels.
                for pair in [[(59, 280), (60, 280)], [(119, 280), (120, 280)],
                             [(90, 259), (90, 260)], [(90, 319), (90, 320)]] {
                    for channel in 0..<3 {
                        let samples = pair.map { (x, y) in tile.rgba[y * 1200 + x * 4 + channel] }
                        XCTAssertLessThanOrEqual(try XCTUnwrap(samples.min()), 128)
                    }
                    for (x, y) in pair { XCTAssertEqual(tile.rgba[y * 1200 + x * 4 + 3], 255) }
                }
            }
            for (x, y) in [(90, 280), (55, 280), (125, 280), (90, 255), (90, 325)] {
                let start = y * 1200 + x * 4
                XCTAssertEqual(Array(tile.rgba[start..<start + 4]), [255, 255, 255, 255])
            }
            let after = try await f.reader.presentationSnapshot(session: session.sessionID, revision: revision)
            XCTAssertEqual(after.readOnlyData, bytes); XCTAssertEqual(after.contentHash, before.contentHash)
            let unchanged = try await f.store.snapshot(sessionID: session.sessionID)
            XCTAssertEqual(unchanged, session)
            let source = try await f.files.read(name)
            XCTAssertEqual(source, bytes)
            XCTAssertNil(f.reader.publicationRequiringInspection)
        }
    }

    func testT030SignedZeroWidthAndHiddenLinksHaveNoBorderInk() async throws {
        let f = try await T028TileFixture.make()
        addTeardownBlock { try await f.finish() }
        for (style, flags) in [("/Border [0 0 0]", 0), ("/BS << /W 0 /S /S >>", 0),
                               ("/Border [0 0 4]", 2), ("/Border [0 0 4]", 32)] {
            let bytes = T028TileFixture.t030ProfileBytes(link: style, linkFlags: String(flags))
            let direct = try await f.directWire(bytes: bytes, includeText: false)
            addTeardownBlock { try await direct.close() }
            let reply = try await f.client.execute(direct.wire, credential: nil,
                sources: [direct.source], stages: [direct.stage])
            try reply.validate(for: direct.wire)
            XCTAssertNil(reply.error); XCTAssertNotNil(reply.stage)
            let pixels = try await T028TileFixture.read(direct.stage)
            XCTAssertEqual(pixels.count, 300 * 400 * 4)
            if pixels.count == 300 * 400 * 4 {
                for y in 250..<330 {
                    let start = y * 1200 + 50 * 4, end = y * 1200 + 130 * 4
                    XCTAssertEqual(pixels.subdata(in: start..<end), Data(repeating: 255, count: end - start))
                }
            }
            let source = try await T028TileFixture.read(direct.source)
            XCTAssertEqual(source, bytes)
        }
    }

    func testT030SignedMalformedOpenPopupAndUnsupportedLinkProfilesRefuse() async throws {
        let f = try await T028TileFixture.make()
        addTeardownBlock { try await f.finish() }
        let popupCases = [
            T028TileFixture.t030ProfileBytes(popup: true, popupState: "true"),
            T028TileFixture.t030ProfileBytes(popup: true, popupState: "0"),
            T028TileFixture.t030ProfileBytes(popup: true, popupParent: "8 0 R"),
            T028TileFixture.t030ProfileBytes(popup: true, popupParent: "4 0 R"),
            T028TileFixture.t030ProfileBytes(popup: true, popupPage: "4 0 R"),
            T028TileFixture.t030ProfileBytes(popup: true, reciprocal: false)
        ]
        let linkCases = ["/Border [0 0]", "/Border [0 0 -1]", "/Border [1 0 4]",
            "/Border [0 0 4 [3 2]]", "/Border [0 0 4] /BS << /W 1 /S /D /D [3 2] >>",
            "/BS << /W 4 /S /B >>", "/BS << /W -1 /S /S >>", "/BS (invalid)",
            "/Border [0 0 4] /C [1 0]", "/Border [0 0 4] /C [2 0 0]",
            "/Border [0 0 4] /C (red)", "/Border [0 0 4] /OC null"]
            .map { T028TileFixture.t030ProfileBytes(link: $0) }
        let visibilityCases = ["8", "16", "256", "-1", "1.5", "(hidden)"]
            .map { T028TileFixture.t030ProfileBytes(link: "/Border [0 0 4]", linkFlags: $0) }
        for bytes in popupCases + linkCases + visibilityCases {
            let direct = try await f.directWire(bytes: bytes, includeText: false)
            addTeardownBlock { try await direct.close() }
            let reply = try await f.client.execute(direct.wire, credential: nil,
                sources: [direct.source], stages: [direct.stage])
            try reply.validate(for: direct.wire)
            XCTAssertEqual(reply.error?.code, .unsupportedContent)
            XCTAssertNil(reply.readerRender); XCTAssertNil(reply.stage)
            XCTAssertEqual(reply.cleanup?.received, 2); XCTAssertEqual(reply.cleanup?.closed, 2)
            let pixels = try await T028TileFixture.read(direct.stage)
            XCTAssertTrue(pixels.isEmpty)
            let source = try await T028TileFixture.read(direct.source)
            XCTAssertEqual(source, bytes)
        }
    }

    func testT030SignedUnsignedSlotIsNotACertificateAndInvalidVOrDocMDPRefuse() async throws {
        let f = try await T028TileFixture.make()
        addTeardownBlock { try await f.finish() }
        // Only the first case omits /V. A present invalid value must never be
        // reclassified as an unsigned slot, including a dangling reference.
        let cases: [(String, String, Bool)] = [("", "", true), ("/V null", "", false),
            ("/V (invalid)", "", false), ("/V 999 0 R", "", false),
            ("", "/Perms << /DocMDP null >>", false),
            ("", "/Perms << /DocMDP 999 0 R >>", false),
            ("/V << /Type /Sig /Reference [<< /TransformMethod /DocMDP /TransformParams << /P 1 >> >>] >>", "", false),
            ("/V << /Type /Sig /Reference [<< /TransformMethod /DocMDP /TransformParams << /P 4 >> >>] >>", "", false)]
        for (value, catalog, unsigned) in cases {
            let bytes = T028TileFixture.t030ProfileBytes(signature: value, catalog: catalog)
            let direct = try await f.directWire(bytes: bytes, includeText: false)
            addTeardownBlock { try await direct.close() }
            var wire = FoundationStageRequest(transport: direct.wire.transport,
                manifest: direct.wire.manifest, phase: .readerInspect)
            wire.readerRender = nil
            let reply = try await f.client.execute(wire, credential: nil, sources: [direct.source], stages: [])
            try reply.validate(for: wire)
            XCTAssertNil(reply.stage); XCTAssertNil(reply.readerRender)
            if unsigned {
                XCTAssertNil(reply.error)
                XCTAssertNotNil(reply.inspection)
                XCTAssertEqual(reply.inspection?.signatureCount, 0)
                XCTAssertEqual(reply.inspection?.certificationPermissions, [])
                XCTAssertEqual(reply.inspection?.policy.certificateSignatures, .absent)
                XCTAssertNotNil(reply.readerDescription)
            } else {
                XCTAssertEqual(reply.error?.code, .unsupportedContent)
                XCTAssertNil(reply.inspection); XCTAssertNil(reply.readerDescription); XCTAssertNil(reply.readerBookmarks)
            }
            let source = try await T028TileFixture.read(direct.source)
            XCTAssertEqual(source, bytes)
            let pixels = try await T028TileFixture.read(direct.stage)
            XCTAssertTrue(pixels.isEmpty)
        }
    }

}

/// Real selected synthetic PDFs with independent literal colour/box/rotation
/// expectations. No simulated transport, parser, permission or success provider.
@MainActor struct T028TileFixture {
    let files: ReaderOwnedFixtures
    let bytes: Data
    let store: SessionStore
    let client: DocumentWorkerClient
    let reader: ReaderDocumentService
    let session: DocumentSession
    let payload: ReaderPresentationSnapshot
    nonisolated enum QuadrantProfile: Sendable {
        case legacySharedLink, ownedNoInkLinks, ownedDefaultBorderLinks, contentOnly
    }
    static func make(profile: QuadrantProfile = .legacySharedLink) async throws -> Self {
        let files = try await ReaderOwnedFixtures.make()
        do {
            let bytes: Data
            if case .legacySharedLink = profile {
                bytes = try await writeFixture(files.url("tiles.pdf"))
            } else {
                bytes = try await writeQualificationFixture(files.url("tiles.pdf"), profile: profile)
            }
            let root = files.url("tile-store")
            let store = SessionStore(rootURL: root), client = DocumentWorkerClient()
            let reader = try ReaderDocumentService(store: store, workspaceURL: root, client: client)
            let session = try await reader.open(.init(id: UUID(), selectedURL: files.url("tiles.pdf"), role: .sourceRead))
            let payload = try await reader.presentationSnapshot(session: session.sessionID,
                revision: XCTUnwrap(session.currentRevisionID), includePDFBytes: false)
            return Self(files: files, bytes: bytes, store: store, client: client, reader: reader, session: session, payload: payload)
        } catch { try await files.finish(); throw error }
    }
    /// Separate raw authored fixture; the adopted four-page fixture and all its
    /// legacy selectors remain unchanged. No SDK serialization creates these APs.
    static func makeCompleteness(pageCount: Int = 8, appearances: Bool = true) async throws -> Self {
        let files = try await ReaderOwnedFixtures.make()
        do {
            let bytes = try await writeCompletenessFixture(files.url("completeness.pdf"),
                pageCount: pageCount, appearances: appearances)
            let root = files.url("completeness-store")
            let store = SessionStore(rootURL: root), client = DocumentWorkerClient()
            let reader = try ReaderDocumentService(store: store, workspaceURL: root, client: client)
            let session = try await reader.open(.init(id: UUID(), selectedURL: files.url("completeness.pdf"), role: .sourceRead))
            let payload = try await reader.presentationSnapshot(session: session.sessionID,
                revision: XCTUnwrap(session.currentRevisionID), includePDFBytes: false)
            return Self(files: files, bytes: bytes, store: store, client: client, reader: reader, session: session, payload: payload)
        } catch { try await files.finish(); throw error }
    }
    @concurrent static func writeAdapterSquareFixture(_ url: URL, savedAppearance: Bool = true) async throws -> Data {
        // Explicitly within the unchanged T017 adapter profile: unique /NM,
        // zero rotation/origin, equal boxes, opaque Square AP with resources.
        let kids = (0..<4).map { "\(3 + $0 * 4) 0 R" }.joined(separator: " ")
        var objects = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Count 4 /Kids [\(kids)] >>"]
        for index in 0..<4 {
            let page = 3 + index * 4
            objects.append("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Resources << >> /Contents \(page + 1) 0 R /Annots [\(page + 2) 0 R \(page + 3) 0 R] >>")
            let ink = "0 0 1 rg 10 10 20 20 re f\n"
            objects.append("<< /Length \(ink.utf8.count) >>\nstream\n" + ink + "endstream")
            objects.append("<< /Type /Annot /Subtype /Square /NM (square-\(index)) /P \(page) 0 R /Rect [60 80 120 140] /F 4 /C [0 1 0] \(savedAppearance ? "/AP << /N 19 0 R >>" : "") >>")
            objects.append("<< /Type /Annot /Subtype /Square /NM (hidden-\(index)) /P \(page) 0 R /Rect [160 230 220 290] /F 2 /AP << /N 20 0 R >> >>")
        }
        for color in ["1 0 1", "1 1 0"] {
            let ink = "\(color) rg 0 0 60 60 re f\n"
            objects.append("<< /Type /XObject /Subtype /Form /BBox [0 0 60 60] /Resources << >> /Length \(ink.utf8.count) >>\nstream\n" + ink + "endstream")
        }
        var data = Data("%PDF-1.7\n".utf8), offsets = [0]
        for (index, object) in objects.enumerated() {
            offsets.append(data.count); data.append(Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8))
        }
        let xref = data.count
        var tail = "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets.dropFirst() { tail += String(format: "%010d 00000 n \n", offset) }
        tail += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        data.append(Data(tail.utf8)); try data.write(to: url, options: .withoutOverwriting)
        return data
    }

    @concurrent static func writeCompletenessFixture(_ url: URL, pageCount: Int, appearances: Bool) async throws -> Data {
        guard (4...1_000).contains(pageCount) else { throw OperationError(code: .resourceLimit) }
        // Each page owns its annotations. Saved AP colors deliberately disagree
        // with /C and the widget /DA; regenerated values cannot satisfy the masks.
        let kids = (0..<pageCount).map { "\(3 + $0 * 5) 0 R" }.joined(separator: " ")
        let tailID = 3 + pageCount * 5
        let fields = (0..<pageCount).map { "\(6 + $0 * 5) 0 R" }.joined(separator: " ")
        var objects = ["<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [\(appearances ? fields : "")] /NeedAppearances false /DA (/Helv 10 Tf 0 1 0 rg) /DR << /Font << /Helv \(tailID + 3) 0 R >> >> >> >>",
                       "<< /Type /Pages /Count \(pageCount) /Kids [\(kids)] >>"]
        for index in 0..<pageCount {
            let page = 3 + index * 5
            objects.append("<< /Type /Page /Parent 2 0 R /MediaBox [10 20 410 520] /CropBox [40 60 340 460] /Rotate \((index % 4) * 90) /Resources << >> /Contents \(page + 1) 0 R /Annots [\(appearances ? "\(page + 2) 0 R \(page + 3) 0 R \(page + 4) 0 R" : "")] >>")
            objects.append("<< /Length 0 >>\nstream\nendstream")
            objects.append("<< /Type /Annot /Subtype /Square /P \(page) 0 R /Rect [70 100 130 160] /F 4 /C [0 1 0] /AP << /N \(tailID) 0 R >> >>")
            objects.append("<< /Type /Annot /Subtype /Widget /P \(page) 0 R /FT /Tx /T (field-\(index)) /V (NOT THE SAVED AP) /DA (/Helv 10 Tf 0 1 0 rg) /Rect [250 350 310 410] /F 4 /AP << /N \(tailID + 1) 0 R >> >>")
            objects.append("<< /Type /Annot /Subtype /Square /P \(page) 0 R /Rect [160 230 220 290] /F 2 /AP << /N \(tailID + 2) 0 R >> >>")
        }
        for color in ["1 0 1", "0 1 1", "1 1 0"] {
            let stream = "\(color) rg 0 0 60 60 re f\n"
            objects.append("<< /Type /XObject /Subtype /Form /BBox [0 0 60 60] /Resources << >> /Length \(stream.utf8.count) >>\nstream\n" + stream + "endstream")
        }
        objects.append("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
        var data = Data("%PDF-1.7\n".utf8), offsets = [0]
        for (index, object) in objects.enumerated() {
            offsets.append(data.count); data.append(Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8))
        }
        let xref = data.count
        var tail = "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets.dropFirst() { tail += String(format: "%010d 00000 n \n", offset) }
        tail += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        data.append(Data(tail.utf8)); try data.write(to: url, options: .withoutOverwriting)
        return data
    }
    @concurrent static func sourceTransformEvidence(_ data: Data) async throws -> String {
        guard let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider) else {
            throw OperationError(code: .verificationFailed)
        }
        return (1...4).map { index in
            let page = document.page(at: index)!
            let transform = page.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: 300, height: 400), rotate: 0, preserveAspectRatio: false)
            return "Independent source page \(index): \(transform); squareRect=\(CGRect(x: 70, y: 100, width: 60, height: 60).applying(transform)); widgetRect=\(CGRect(x: 250, y: 350, width: 60, height: 60).applying(transform))"
        }.joined(separator: "\n")
    }
    func render(_ ordinal: Int, width: Int = 300, height: Int = 400) async throws -> ReaderRenderPage {
        try await reader.renderPage(session: session.sessionID, revision: XCTUnwrap(session.currentRevisionID),
            viewport: .init(pageID: session.pageIDs[ordinal], pixelWidth: width, pixelHeight: height))
    }
    func finish() async throws { try await reader.finish(); try await files.finish() }
    struct Direct: Sendable {
        let wire: FoundationStageRequest
        let source: FileHandle
        let stage: FileHandle
        @concurrent func close() async throws { try source.close(); try stage.close() }
    }
    func directWire(bytes: Data, includeText: Bool) async throws -> Direct {
        let file = try await Self.source(root: files.root, bytes: bytes)
        let stage = try await Self.stage(root: files.root)
        let request = ReaderRenderRequest(pageID: session.pageIDs[0], pixelWidth: 300, pixelHeight: 400, includeText: includeText)
        let operation = OperationRequest(operationID: UUID(), sessionID: session.sessionID,
            expectedRevisionID: try XCTUnwrap(session.currentRevisionID), command: .reader(command: .describe), idempotencyKey: UUID())
        let binding = RevisionBinding(revisionID: operation.expectedRevisionID, contentHash: file.hash)
        let source = WorkerSourceDescriptor(operationID: operation.operationID, sessionID: operation.sessionID,
            revision: binding, identity: SourceIdentity(resourceIdentifier: file.identity, contentHash: file.hash), byteCount: Int64(bytes.count))
        let transport = WorkerTransportRequest(schemaVersion: 1, operation: operation, sources: [source],
            stage: WorkerStageDescriptor(stageID: UUID(), resourceIdentifier: stage.identity, byteLimit: Int64(request.byteCount)))
        var wire = FoundationStageRequest(transport: transport, manifest: PageManifest(pageIDs: session.pageIDs), phase: .readerRender)
        wire.readerRender = request
        return Direct(wire: wire, source: file.handle, stage: stage.handle)
    }
    @concurrent private static func source(root: URL, bytes: Data) async throws -> (handle: FileHandle, identity: Data, hash: String) {
        let url = root.appendingPathComponent("direct-source-" + UUID().uuidString + ".pdf")
        try bytes.write(to: url, options: .withoutOverwriting)
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw OperationError(code: .verificationFailed) }
        var value = stat()
        guard fstat(fd, &value) == 0 else { _ = Darwin.close(fd); throw OperationError(code: .verificationFailed) }
        var device = UInt64(UInt32(bitPattern: value.st_dev)).bigEndian, inode = UInt64(value.st_ino).bigEndian
        let identity = withUnsafeBytes(of: &device) { Data($0) } + withUnsafeBytes(of: &inode) { Data($0) }
        return (FileHandle(fileDescriptor: fd, closeOnDealloc: false), identity, FoundationStageHostIO.hash(bytes))
    }
    @concurrent static func protectedBytes(_ bytes: Data) async throws -> (bytes: Data, user: EphemeralPDFCredential, owner: EphemeralPDFCredential) {
        try protectedBytesSynchronously(bytes)
    }
    private nonisolated static func protectedBytesSynchronously(_ bytes: Data) throws -> (bytes: Data, user: EphemeralPDFCredential, owner: EphemeralPDFCredential) {
        let user = UUID().uuidString, owner = UUID().uuidString
        let document = try XCTUnwrap(PDFDocument(data: bytes))
        let protected = try XCTUnwrap(document.dataRepresentation(options: [
            PDFDocumentWriteOption.ownerPasswordOption.rawValue: owner,
            PDFDocumentWriteOption.userPasswordOption.rawValue: user,
            PDFDocumentWriteOption.accessPermissionsOption.rawValue: NSNumber(value: PDFAccessPermissions.allowsDocumentChanges.rawValue)]))
        return (protected, try EphemeralPDFCredential(password: user), try EphemeralPDFCredential(password: owner))
    }
    @concurrent static func stage(root: URL) async throws -> (handle: FileHandle, identity: Data) {
        let url = root.appendingPathComponent("raw-stage-" + UUID().uuidString)
        let fd = Darwin.open(url.path, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw OperationError(code: .verificationFailed) }
        var value = stat()
        guard fstat(fd, &value) == 0 else { _ = Darwin.close(fd); throw OperationError(code: .verificationFailed) }
        var device = UInt64(UInt32(bitPattern: value.st_dev)).bigEndian, inode = UInt64(value.st_ino).bigEndian
        let identity = withUnsafeBytes(of: &device) { Data($0) } + withUnsafeBytes(of: &inode) { Data($0) }
        return (FileHandle(fileDescriptor: fd, closeOnDealloc: false), identity)
    }
    @concurrent static func read(_ handle: FileHandle) async throws -> Data {
        try handle.seek(toOffset: 0); return try handle.readToEnd() ?? Data()
    }
    @concurrent static func oracle(_ bytes: Data, ordinal: Int, width: Int, height: Int) async throws -> Data {
        try oracleSynchronously(bytes, ordinal: ordinal, width: width, height: height)
    }
    private nonisolated static func oracleSynchronously(_ bytes: Data, ordinal: Int, width: Int, height: Int) throws -> Data {
        guard let provider = CGDataProvider(data: bytes as CFData), let doc = CGPDFDocument(provider),
              let page = doc.page(at: ordinal + 1) else { throw OperationError(code: .invalidPDF) }
        var data = Data(count: width * height * 4)
        try data.withUnsafeMutableBytes { storage in
            guard let ctx = CGContext(data: storage.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw OperationError(code: .resourceLimit)
            }
            let rect = CGRect(x: 0, y: 0, width: width, height: height)
            ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(rect)
            // Public CG fitting alone does not enlarge on the pinned runtime.
            // Derive visible point dimensions from the SOURCE page, then scale
            // pixels explicitly; literal masks independently constrain this oracle.
            let crop = page.getBoxRect(.cropBox).intersection(page.getBoxRect(.mediaBox))
            let rotated = page.rotationAngle % 180 != 0
            let points = CGRect(x: 0, y: 0, width: rotated ? crop.height : crop.width,
                height: rotated ? crop.width : crop.height)
            guard points.width > 0, points.height > 0 else { throw OperationError(code: .invalidPDF) }
            ctx.clip(to: rect)
            ctx.scaleBy(x: rect.width / points.width, y: rect.height / points.height)
            ctx.concatenate(page.getDrawingTransform(.cropBox, rect: points, rotate: 0, preserveAspectRatio: false))
            ctx.drawPDFPage(page)
        }
        return data
    }
    /// Literal authored quadrant masks, with no page/renderer transform or
    /// decoded production pixels. Screen order is TL, TR, BL, BR at each /Rotate.
    nonisolated static func literalQuadrants(ordinal: Int, width: Int, height: Int) -> Data {
        let order = [[2, 3, 0, 1], [0, 2, 1, 3], [1, 0, 3, 2], [3, 1, 2, 0]][ordinal]
        let colors: [[UInt8]] = [[255, 0, 0, 255], [0, 255, 0, 255], [0, 0, 255, 255], [0, 0, 0, 255]]
        var pixels = Data()
        pixels.reserveCapacity(width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let quadrant = (y < height / 2 ? 0 : 2) + (x < width / 2 ? 0 : 1)
                pixels.append(contentsOf: colors[order[quadrant]])
            }
        }
        return pixels
    }
    /// Additive qualification INPUT only. Legacy writer below stays byte-for-
    /// byte intact. Keep original page/content IDs, boxes, rotations and streams.
    @concurrent private static func writeQualificationFixture(_ url: URL, profile: QuadrantProfile) async throws -> Data {
        let links: Bool, border: String
        switch profile {
        case .ownedNoInkLinks: links = true; border = " /Border [0 0 0]"
        case .ownedDefaultBorderLinks: links = true; border = ""
        case .contentOnly: links = false; border = ""
        case .legacySharedLink: return try await writeFixture(url)
        }
        var objects = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Count 4 /Kids [3 0 R 5 0 R 7 0 R 9 0 R] >>"]
        let stream = "1 0 0 rg 40 60 150 200 re f\n0 1 0 rg 190 60 150 200 re f\n0 0 1 rg 40 260 150 200 re f\n0 0 0 rg 190 260 150 200 re f\n"
        for ordinal in 0..<4 {
            let annots = links ? " /Annots [\(11 + ordinal) 0 R]" : ""
            objects.append("<< /Type /Page /Parent 2 0 R /MediaBox [10 20 410 520] /CropBox [40 60 340 460] /Rotate \(ordinal * 90) /Resources << >> /Contents \(4 + ordinal * 2) 0 R\(annots) >>")
            objects.append("<< /Length \(stream.utf8.count) >>\nstream\n" + stream + "endstream")
        }
        if links {
            for ordinal in 0..<4 {
                objects.append("<< /Type /Annot /Subtype /Link /P \(3 + ordinal * 2) 0 R /Rect [50 70 100 100]\(border) /A << /S /URI /URI (https://example.invalid) >> >>")
            }
        }
        var data = Data("%PDF-1.7\n".utf8), offsets = [0]
        for (index, object) in objects.enumerated() {
            offsets.append(data.count); data.append(Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8))
        }
        let xref = data.count
        var tail = "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets.dropFirst() { tail += String(format: "%010d 00000 n \n", offset) }
        tail += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        data.append(Data(tail.utf8)); try data.write(to: url, options: .withoutOverwriting)
        return data
    }
    @concurrent private static func writeFixture(_ url: URL) async throws -> Data {
        var objects = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Count 4 /Kids [3 0 R 5 0 R 7 0 R 9 0 R] >>"]
        let stream = "1 0 0 rg 40 60 150 200 re f\n0 1 0 rg 190 60 150 200 re f\n0 0 1 rg 40 260 150 200 re f\n0 0 0 rg 190 260 150 200 re f\n"
        for ordinal in 0..<4 {
            objects.append("<< /Type /Page /Parent 2 0 R /MediaBox [10 20 410 520] /CropBox [40 60 340 460] /Rotate \(ordinal * 90) /Resources << >> /Contents \(4 + ordinal * 2) 0 R /Annots [11 0 R] >>")
            objects.append("<< /Length \(stream.utf8.count) >>\nstream\n" + stream + "endstream")
        }
        objects.append("<< /Type /Annot /Subtype /Link /Rect [50 70 100 100] /A << /S /URI /URI (https://example.invalid) >> >>")
        var data = Data("%PDF-1.7\n".utf8), offsets = [0]
        for (index, object) in objects.enumerated() {
            offsets.append(data.count); data.append(Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8))
        }
        let xref = data.count
        var tail = "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets.dropFirst() { tail += String(format: "%010d 00000 n \n", offset) }
        tail += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        data.append(Data(tail.utf8)); try data.write(to: url, options: .withoutOverwriting)
        return data
    }
}

// Raw, bounded, additive fixture only. Existing strict T028 fixtures remain intact.
extension T028TileFixture {
    @concurrent static func t030Write(_ bytes: Data, to url: URL) async throws {
        try bytes.write(to: url, options: .withoutOverwriting)
    }

    /// Independent classic-xref literals; never produced by the adapter under test.
    /// Four pages match directWire's existing manifest, with unique annotation owners.
    nonisolated static func t030ProfileBytes(link: String = "/Border [0 0 0]", linkFlags: String = "0",
        popup: Bool = false, popupState: String = "false", popupParent: String = "7 0 R",
        popupPage: String = "3 0 R", reciprocal: Bool = true, signature: String? = nil, catalog: String = "") -> Data {
        var objects = [
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [\(signature == nil ? "" : "11 0 R")] >> \(catalog) >>",
            "<< /Type /Pages /Count 4 /Kids [3 0 R 4 0 R 5 0 R 6 0 R] /MediaBox [0 0 300 400] >>",
            "<< /Type /Page /Parent 2 0 R /Resources << >> /Annots [7 0 R 8 0 R 9 0 R \(popup ? "10 0 R" : "") \(signature == nil ? "" : "11 0 R")] >>"
        ]
        for _ in 0..<3 { objects.append("<< /Type /Page /Parent 2 0 R /Resources << >> >>") }
        objects.append("<< /Type /Annot /Subtype /Text /NM (literal-note) /P 3 0 R /Rect [20 20 40 40] /C [1 0 0] /Contents (saved note) /AP << /N 12 0 R >> \(popup && reciprocal ? "/Popup 10 0 R" : "") >>")
        objects.append("<< /Type /Annot /Subtype /Stamp /NM (literal-stamp) /P 3 0 R /Rect [160 180 200 200] /C [0 1 0] /Name /Approved /AP << /N 13 0 R >> >>")
        objects.append("<< /Type /Annot /Subtype /Link /P 3 0 R /Rect [60 80 120 140] /F \(linkFlags) \(link) /A << /S /URI /URI (https://example.invalid/t030-never-dispatched) >> >>")
        objects.append("<< /Type /Annot /Subtype /Popup /P \(popupPage) /Rect [210 250 280 350] /Parent \(popupParent) /Open \(popupState) >>")
        objects.append("<< /Type /Annot /Subtype /Widget /P 3 0 R /Rect [210 20 280 50] /FT /Sig /T (Unsigned slot) \(signature ?? "") >>")
        for (color, width, height) in [("0 1 1", 20, 20), ("1 0 1", 40, 20)] {
            let ink = "\(color) rg 0 0 \(width) \(height) re f\n"
            objects.append("<< /Type /XObject /Subtype /Form /BBox [0 0 \(width) \(height)] /Resources << >> /Length \(ink.utf8.count) >>\nstream\n\(ink)endstream")
        }
        var data = Data("%PDF-1.7\n".utf8), offsets = [0]
        for (index, object) in objects.enumerated() {
            offsets.append(data.count); data.append(Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8))
        }
        let xref = data.count
        data.append(Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8))
        for offset in offsets.dropFirst() { data.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        data.append(Data("trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return data
    }

    // IDs follow the raw fixture's ten existing objects. The nested Form has
    // zero stream bytes and a valid OCMD dependency; no dangling references.
    nonisolated static var optionalContentObjects: [String] { [
        "<< /Type /OCG /Name (Hidden saved ink) >>",
        "<< /Type /OCMD /OCGs [11 0 R] /P /AllOn >>",
        "<< /Type /XObject /Subtype /Form /BBox [0 0 1 1] /Resources << >> /OC 12 0 R /Length 0 >>\nstream\nendstream"
    ] }
    @concurrent static func optionalContentPageCount(_ bytes: Data) async throws -> Int {
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        let document = try XCTUnwrap(CGPDFDocument(provider))
        XCTAssertFalse(document.isEncrypted)
        return document.numberOfPages
    }
    nonisolated static func readerDisplayProfileBytes(
        normal: String = "/AP << /N 8 0 R >>", flags: Int = 0, duplicate: Bool = false,
        resource: String = "", needsAppearances: Bool = false,
        catalog: String = "", annotation: String = "", appearance: String = "", extraObjects: [String] = [], subtype: String = "Square", annotationColor: String = "/C [0 1 0]"
    ) -> Data {
        var objects = [
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /NeedAppearances \(needsAppearances ? "true" : "false") /Fields [] >>\(catalog.isEmpty ? "" : " " + catalog) >>",
            "<< /Type /Pages /Count 4 /Kids [3 0 R 4 0 R 5 0 R 6 0 R] /MediaBox [0 0 300 400] /CropBox [0 0 300 400] /Rotate 0 >>"
        ]
        for index in 0..<4 {
            objects.append("<< /Type /Page /Parent 2 0 R /Resources << >> /Annots [\(index == 0 ? (duplicate ? "7 0 R 7 0 R" : "7 0 R 10 0 R") : "")] >>")
        }
        objects.append("<< /Type /Annot /Subtype /\(subtype) /NM (duplicate-name) /P 3 0 R /Rect [60 80 120 140] \(annotationColor) /F \(flags) \(normal)\(annotation.isEmpty ? "" : " " + annotation) >>")
        for color in ["0 1 1", "1 0 1"] {
            let stream = "\(color) rg 10 20 60 60 re f\n"
            objects.append("<< /Type /XObject /Subtype /Form /BBox [10 20 70 80] /Matrix [0 1 -1 0 80 -10] \(appearance.isEmpty ? "" : appearance + " ")/Resources << \(resource) >> /Length \(stream.utf8.count) >>\nstream\n" + stream + "endstream")
        }
        // Duplicate /NM is intentionally inert; the owning array position is used.
        objects.append("<< /Type /Annot /Subtype /Square /NM (duplicate-name) /P 3 0 R /Rect [160 230 220 290] /F 32 /C [1 1 0] >>")
        // Append before writing: every object offset, /Size and startxref is
        // recomputed by the existing classic-xref writer; no byte splicing.
        objects.append(contentsOf: extraObjects)
        var data = Data("%PDF-1.7\n".utf8), offsets = [0]
        for (index, object) in objects.enumerated() {
            offsets.append(data.count); data.append(Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8))
        }
        let xref = data.count
        var tail = "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets.dropFirst() { tail += String(format: "%010d 00000 n \n", offset) }
        tail += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        data.append(Data(tail.utf8)); return data
    }
}
