import CryptoKit
import Darwin
import Foundation
import XCTest
@testable import LDUPdf

/// ADMIN measurement only: export exact synthetic source/producer bytes from
/// the real signed worker. A diagnostic PASS never qualifies T033–T036. The
/// beforeClose mode forces failure/rollback even if a producer passes its gate.
/// Run these selectors serially, with no other native work in flight.
@MainActor final class EditingCandidateDiagnosticsTests: XCTestCase {

    func testADMINCaptureT033TextAddBeforeStrictVerification() async throws {
        let label = "T033-text-add", f = try T033Fixtures.make(variant: "ordinary", subset: false)
        let client = DocumentWorkerClient()
        defer {
            if client.foundationDrained { XCTAssertNoThrow(try f.finish()) }
            else { XCTFail("Undrained diagnostic: retaining text fixture and its descriptors at \(f.root.path)") }
            client.close()
        }
        attachPDF(f.bytes, name: label + "-source")
        let frame = PDFRect(x: 72, y: 640, width: 300, height: 90)
        let command = EditingCommand.addText(pageID: f.page, text: "NEW_T033", origin: .init(x: 72, y: 650),
            style: .init(fontName: "T033Synthetic", fontSize: 18,
                color: .init(red: 0.1, green: 0.2, blue: 0.8, alpha: 1), alignment: .left))
        let request: FoundationStageRequest
        do {
            // Preview/ack is real and completes before arming any diagnostic hold.
            let previewRequest = try f.request(command,
                options: T033TextOptions(font: T033Fixtures.font(), frame: frame, previewOnly: true))
            let reply = try await client.execute(previewRequest, credential: f.credential, sources: [f.source], stages: [])
            if let error = reply.error { throw error }
            XCTAssertNil(reply.stage); XCTAssertTrue(client.foundationDrained)
            let preview = try XCTUnwrap(reply.textEditing?.preview, "Real text preview required before acknowledgement")
            try f.assertOriginalAndStage(empty: true)
            request = try f.request(command,
                options: T033TextOptions(font: T033Fixtures.font(), frame: frame, acceptedPreview: preview.digest))
        } catch {
            attachStatus(["lane": label, "status": "notProduced", "phase": "previewOrAcknowledgement",
                "error": (error as? OperationError)?.code.rawValue ?? "nonOperationError",
                "sourceSHA256": Self.hash(f.bytes), "sourceByteCount": f.bytes.count,
                "drained": client.foundationDrained, "qualification": false], label: label)
            if client.foundationDrained { try f.assertOriginalAndStage(empty: true) }
            throw error
        }
        try await capture(label, request: request, client: client, source: f.source, stage: f.stage,
            sourceURL: f.root.appendingPathComponent("original.pdf"), original: f.bytes, sourceAlreadyAttached: true)
    }

    func testADMINCaptureT034ImageAddBeforeStrictVerification() async throws {
        try await withFiles("T034-image-add", bytes: T034Fixture.pdf(), pageCount: 2) { f, client in
            let resource = try T034Fixture.resource()
            var request = f.request(.addImage(pageID: f.pages[0], bounds: T034Fixture.quad(140, 30),
                resourceID: resource.resourceID), phase: .imageEdit)
            request.imageResources = [resource]
            try await self.capture("T034-image-add", request: request, client: client, files: f)
        }
    }

    func testADMINCaptureT035WebLinkAddBeforeStrictVerification() async throws {
        try await withFiles("T035-web-link-add", bytes: T035Fixture.pdf(), pageCount: 2) { f, client in
            let bounds = PDFQuad(lowerLeft: .init(x: 70, y: 160), lowerRight: .init(x: 150, y: 160),
                upperRight: .init(x: 150, y: 180), upperLeft: .init(x: 70, y: 180))
            let request = f.request(.addLink(pageID: f.pages[0], bounds: bounds,
                target: .web(url: "https://example.org/diagnostic")), phase: .contentEdit)
            try await self.capture("T035-web-link-add", request: request, client: client, files: f)
        }
    }

    func testADMINCaptureT036WatermarkAddBeforeStrictVerification() async throws {
        try await withFiles("T036-watermark-add", bytes: T036Fixtures.pdf(), pageCount: 3) { f, client in
            let spec = PresentationSpecValue(elementID: UUID(), kind: .watermark, pageIDs: [f.pages[0]], value: "DIAGNOSTIC",
                style: .init(fontName: "Helvetica", fontSize: 12, color: nil, alignment: .left),
                color: .init(red: 0.8, green: 0.2, blue: 0.1, alpha: 1), opacity: 0.5, position: .init(x: 72, y: 150),
                batesPrefix: nil, batesSuffix: nil, batesStart: nil, batesPadding: nil)
            var request = f.request(.setPresentation(spec: spec), phase: .presentationEdit)
            request.presentation = try PresentationEditingOptions(previous: nil, mediaBox: nil)
            try await self.capture("T036-watermark-add", request: request, client: client, files: f)
        }
    }

    func testADMINCaptureT036WatermarkEditBeforeStrictVerification() async throws {
        let id = UUID()
        func spec(_ pages: [PageID], _ value: String, _ alternate: Bool) -> PresentationSpecValue {
            PresentationSpecValue(elementID: id, kind: .watermark, pageIDs: [pages[0], pages[2]], value: value,
                style: .init(fontName: "Helvetica", fontSize: 12, color: nil, alignment: .left),
                color: .init(red: alternate ? 0.1 : 0.8, green: 0.2, blue: alternate ? 0.8 : 0.1, alpha: 1),
                opacity: 0.5, position: .init(x: 72, y: 150), batesPrefix: nil, batesSuffix: nil, batesStart: nil, batesPadding: nil)
        }
        var saved: Data?
        try await withFiles("T036-watermark-first", bytes: T036Fixtures.pdf(), pageCount: 3) { f, client in
            var request = f.request(.setPresentation(spec: spec(f.pages, "FIRST {page}", false)), phase: .presentationEdit)
            request.presentation = try PresentationEditingOptions(previous: nil, mediaBox: nil)
            let reply = try await client.execute(request, credential: nil, sources: [f.source], stages: [f.stage])
            XCTAssertNil(reply.error); _ = try XCTUnwrap(reply.stage)
            saved = try EditingDiagnosticFiles.read(f.stage)
        }
        let source = try XCTUnwrap(saved)
        try await withFiles("T036-watermark-edit", bytes: source, pageCount: 3) { f, client in
            let previous = try PresentationElement(spec: spec(f.pages, "FIRST {page}", false),
                binding: .init(sessionID: f.session, revisionID: f.revision), origin: .appCreated(tag: .init(elementID: id, kind: .watermark)))
            var request = f.request(.setPresentation(spec: spec(f.pages, "SECOND {page}", true)), phase: .presentationEdit)
            request.presentation = try PresentationEditingOptions(previous: previous, mediaBox: nil)
            try await self.capture("T036-watermark-edit", request: request, client: client, files: f)
        }
    }

    func testADMINCaptureT036WatermarkRemoveBeforeStrictVerification() async throws {
        try await capturePresentationLifecycle(kind: .watermark, removing: true)
    }
    func testADMINCaptureT036BackgroundEditBeforeStrictVerification() async throws {
        try await capturePresentationLifecycle(kind: .background, removing: false)
    }
    private func capturePresentationLifecycle(kind: PresentationKindValue, removing: Bool) async throws {
        let id = UUID()
        func spec(_ pages: [PageID], _ step: Int) -> PresentationSpecValue {
            PresentationSpecValue(elementID: id, kind: kind, pageIDs: [pages[0], pages[2]], value: kind == .background ? "" : (step == 0 ? "FIRST" : "SECOND"),
                style: kind == .background ? nil : .init(fontName: "Helvetica", fontSize: 12, color: nil, alignment: .left),
                color: .init(red: step == 0 ? 0.8 : 0.1, green: 0.2, blue: step == 0 ? 0.1 : 0.8, alpha: 1),
                opacity: 0.5, position: kind == .background ? nil : .init(x: 72, y: 150), batesPrefix: nil, batesSuffix: nil, batesStart: nil, batesPadding: nil)
        }
        var source = T036Fixtures.pdf()
        for step in 0..<(removing ? 2 : 1) {
            try await withFiles("T036-admin-prefix", bytes: source, pageCount: 3) { f, client in
                let previous = step == 0 ? nil : try PresentationElement(spec: spec(f.pages, 0), binding: .init(sessionID: f.session, revisionID: f.revision), origin: .appCreated(tag: .init(elementID: id, kind: kind)))
                var request = f.request(.setPresentation(spec: spec(f.pages, step)), phase: .presentationEdit)
                request.presentation = try PresentationEditingOptions(previous: previous, mediaBox: nil)
                let reply = try await client.execute(request, credential: nil, sources: [f.source], stages: [f.stage])
                XCTAssertNil(reply.error); _ = try XCTUnwrap(reply.stage); source = try EditingDiagnosticFiles.read(f.stage)
            }
        }
        try await withFiles("T036-admin-terminal", bytes: source, pageCount: 3) { f, client in
            let previous = try PresentationElement(spec: spec(f.pages, removing ? 1 : 0), binding: .init(sessionID: f.session, revisionID: f.revision), origin: .appCreated(tag: .init(elementID: id, kind: kind)))
            let command: EditingCommand = removing ? .removePresentation(elementID: id) : .setPresentation(spec: spec(f.pages, 1))
            var request = f.request(command, phase: .presentationEdit)
            request.presentation = try PresentationEditingOptions(previous: previous, mediaBox: nil)
            try await self.capture(removing ? "T036-watermark-remove" : "T036-background-edit", request: request, client: client, files: f)
        }
    }

    func testADMINCaptureT036ExplicitImportedRemoveBeforeStrictVerification() async throws {
        try await withFiles("T036-imported-remove", bytes: T036Fixtures.pdf(), pageCount: 3) { f, client in
            let binding = T036FixtureBinding(root: f.root, session: f.session, revision: f.revision, pages: f.pages)
            let spec = PresentationSpecValue(elementID: UUID(), kind: .watermark, pageIDs: [f.pages[0]], value: "REPLACED",
                style: .init(fontName: "Helvetica", fontSize: 12, color: nil, alignment: .left),
                color: .init(red: 0.8, green: 0.2, blue: 0.1, alpha: 1), opacity: 0.5, position: .init(x: 72, y: 150),
                batesPrefix: nil, batesSuffix: nil, batesStart: nil, batesPadding: nil)
            let selector = try T036Fixtures.selector(binding, bytes: f.bytes, ordinal: 0, object: 0, rect: CGRect(x: 20, y: 20, width: 40, height: 30))
            let selected = try PresentationElement(spec: spec, binding: binding.binding, origin: .imported(selectors: [selector]))
            var request = f.request(.removePresentation(elementID: spec.elementID), phase: .presentationEdit)
            request.presentation = try PresentationEditingOptions(previous: selected, mediaBox: nil)
            try await self.capture("T036-imported-remove", request: request, client: client, files: f)
        }
    }

    func testADMINCaptureT036MetadataBeforeStrictVerification() async throws {
        try await withFiles("T036-metadata", bytes: T036Fixtures.pdf(), pageCount: 3) { f, client in
            var request = f.request(.setMetadata(fields: .init(title: "Diagnostic title", author: "Synthetic",
                subject: "Exact producer bytes", keywords: ["diagnostic"])), phase: .presentationEdit)
            request.presentation = try PresentationEditingOptions(previous: nil, mediaBox: nil)
            try await self.capture("T036-metadata", request: request, client: client, files: f)
        }
    }

    func testADMINCaptureT035XYZBeforeStrictVerification() async throws {
        try await withFiles("T035-xyz", bytes: T035Fixture.pdf(), pageCount: 2) { f, client in
            let bounds = PDFQuad(lowerLeft: .init(x: 70, y: 160), lowerRight: .init(x: 150, y: 160),
                upperRight: .init(x: 150, y: 180), upperLeft: .init(x: 70, y: 180))
            let request = f.request(.addLink(pageID: f.pages[0], bounds: bounds,
                target: .internal(anchor: ReaderAnchor(pageID: f.pages[1], point: .init(x: 25, y: 350)))), phase: .contentEdit)
            try await self.capture("T035-xyz", request: request, client: client, files: f)
        }
    }

    func testADMINCaptureT036EmptyMetadataBeforeStrictVerification() async throws {
        try await withFiles("T036-empty-metadata", bytes: T036Fixtures.pdf(), pageCount: 3) { f, client in
            var request = f.request(.setMetadata(fields: .init(title: "", author: nil, subject: "", keywords: [])), phase: .presentationEdit)
            request.presentation = try PresentationEditingOptions(previous: nil, mediaBox: nil)
            try await self.capture("T036-empty-metadata", request: request, client: client, files: f)
        }
    }

    func testADMINCaptureT036CustomMetadataBeforeStrictVerification() async throws {
        let bytes = T036Fixtures.pdf(info: "<< /Title (OLD) /Producer (retained) /CreationDate (D:20260101000000Z) /Private (canary) >>")
        try await withFiles("T036-custom-metadata", bytes: bytes, pageCount: 3) { f, client in
            var request = f.request(.setMetadata(fields: .init(title: "Résumé 日本語", author: "", subject: nil, keywords: ["alpha", "beta"])), phase: .presentationEdit)
            request.presentation = try PresentationEditingOptions(previous: nil, mediaBox: nil)
            try await self.capture("T036-custom-metadata", request: request, client: client, files: f)
        }
    }

    private func capture(_ label: String, request: FoundationStageRequest, client: DocumentWorkerClient,
                         files: EditingDiagnosticFiles) async throws {
        try await capture(label, request: request, client: client, source: files.source, stage: files.stage,
            sourceURL: files.sourceURL, original: files.bytes)
    }

    private func capture(_ label: String, request: FoundationStageRequest, client: DocumentWorkerClient,
                         source: FileHandle, stage: FileHandle, sourceURL: URL, original: Data,
                         sourceAlreadyAttached: Bool = false) async throws {
        if !sourceAlreadyAttached { attachPDF(original, name: label + "-source") }
        let id = request.transport.operation.operationID
        client.armFoundationForQualification(.beforeClose)
        let pending = Task { @MainActor in
            try await client.execute(request, credential: nil, sources: [source], stages: [stage])
        }
        var held: FoundationQualificationObservation?
        var diagnosticError: String?
        do {
            let limit = ContinuousClock.now.advanced(by: .seconds(6))
            while ContinuousClock.now < limit {
                do {
                    if let value = try await client.controlFoundationForQualification(id, action: "observe"),
                       value.phase == .closeHeld { held = value; break }
                } catch let failure as OperationError where failure.code == .resourceLimit {
                    // The existing arm/control slot can still be occupied.
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            if held == nil { diagnosticError = "closeHeldNotObserved" }
        } catch { diagnosticError = "observe:" + ((error as? OperationError)?.code.rawValue ?? "nonOperationError") }

        // Export BEFORE release/teardown. No stage/source fallback can stand in
        // for a missing producer candidate. Oversize candidates are not captured
        // by the existing sideband; the cap is intentionally unchanged.
        let candidate = held?.readerEvidence
        if let candidate { attachPDF(candidate, name: label + "-candidate") }
        else { diagnosticError = diagnosticError ?? "notProduced:refusedBeforeCaptureOrExceeded32768Bytes" }
        if let held, let observation = try? JSONEncoder().encode(held) {
            attach(observation, name: label + "-closeHeld.json", type: "public.json")
        }

        // This common tail always releases and awaits the actual task, including
        // observation/capture failures. Cancellation is only a fallback if the
        // control channel itself failed; abandonment releases its DEBUG hold.
        do {
            let limit = ContinuousClock.now.advanced(by: .seconds(1))
            while true {
                do {
                    _ = try await client.controlFoundationForQualification(id, action: "release")
                    break
                } catch let failure as OperationError where failure.code == .resourceLimit && ContinuousClock.now < limit {
                    try await Task.sleep(for: .milliseconds(10))
                }
            }
        } catch {
            diagnosticError = diagnosticError ?? "release:" + ((error as? OperationError)?.code.rawValue ?? "nonOperationError")
            pending.cancel()
        }
        let completion = await pending.result
        if !client.foundationDrained {
            // Drain host-owned duplicates before one explicit diagnostic cleanup
            // recovery query. No operation is replayed and no deadline is changed.
            let limit = ContinuousClock.now.advanced(by: .seconds(2))
            while ContinuousClock.now < limit {
                if (try? client.qualificationSnapshot().ownedHandleCount) == 0 { break }
                await Task.yield()
                try? await Task.sleep(for: .milliseconds(10))
            }
            do { try await client.recover() }
            catch { diagnosticError = diagnosticError ?? "drain:" + ((error as? OperationError)?.code.rawValue ?? "nonOperationError") }
        }

        var status: [String: Any] = ["lane": label, "operationID": id.uuidString,
            "status": candidate == nil ? "notProduced" : "captured", "qualification": false,
            "sourceSHA256": Self.hash(original), "sourceByteCount": original.count,
            "candidateSHA256": (candidate.map(Self.hash) as Any?) ?? NSNull(),
            "candidateByteCount": (candidate.map(\.count) as Any?) ?? NSNull(),
            "closeHeldObserved": held != nil, "drained": client.foundationDrained,
            "captureLimit": 32_768, "diagnosticError": (diagnosticError as Any?) ?? NSNull()]
        switch completion {
        case .success(let reply):
            status["actualReplyError"] = (reply.error?.code.rawValue as Any?) ?? NSNull()
            status["actualCleanupReceived"] = reply.cleanup != nil
            XCTAssertNotNil(reply.error, "beforeClose diagnostic cannot certify a positive edit")
            XCTAssertNil(reply.stage); XCTAssertNotNil(reply.cleanup)
        case .failure(let error):
            status["actualThrownError"] = (error as? OperationError)?.code.rawValue ?? "nonOperationError"
            diagnosticError = diagnosticError ?? "executeThrew"
            status["diagnosticError"] = diagnosticError ?? "executeThrew"
        }
        if let terminal = client.lastFoundationObservationForQualification,
           let observation = try? JSONEncoder().encode(terminal) {
            attach(observation, name: label + "-terminal.json", type: "public.json")
        }
        attachStatus(status, label: label)
        // An undrained fixture is retained by the caller, with open borrowed FDs.
        guard client.foundationDrained else {
            XCTFail("Diagnostic did not drain; retain fixture for parent inspection")
            throw OperationError(code: .recoveryRequired)
        }
        XCTAssertEqual(try Data(contentsOf: sourceURL), original)
        XCTAssertEqual(try EditingDiagnosticFiles.read(stage), Data())
        if let candidate {
            XCTAssertFalse(candidate.isEmpty); XCTAssertTrue(candidate.starts(with: Data("%PDF-".utf8)))
            XCTAssertNotEqual(candidate, original, "Actual add must produce distinct candidate bytes")
        }
        guard diagnosticError == nil, candidate != nil else {
            XCTFail("\(label): \(diagnosticError ?? "notProduced"); no candidate fabricated")
            throw OperationError(code: .verificationFailed)
        }
    }

    private func withFiles(_ label: String, bytes: Data, pageCount: Int,
                           _ body: (EditingDiagnosticFiles, DocumentWorkerClient) async throws -> Void) async throws {
        let f = try EditingDiagnosticFiles(label: label, bytes: bytes, pageCount: pageCount)
        let client = DocumentWorkerClient()
        defer {
            if client.foundationDrained { XCTAssertNoThrow(try f.close()) }
            else { XCTFail("Undrained diagnostic: retaining fixture and descriptors at \(f.root.path)") }
            client.close()
        }
        try await body(f, client)
    }
    private func attachPDF(_ bytes: Data, name: String) {
        attach(bytes, name: name + "-" + Self.hash(bytes) + ".pdf", type: "com.adobe.pdf")
    }
    private func attach(_ bytes: Data, name: String, type: String) {
        let evidence = XCTAttachment(data: bytes, uniformTypeIdentifier: type)
        evidence.name = name; evidence.lifetime = .keepAlways; add(evidence)
    }
    private func attachStatus(_ status: [String: Any], label: String) {
        do { attach(try JSONSerialization.data(withJSONObject: status, options: [.sortedKeys]), name: label + "-status.json", type: "public.json") }
        catch { XCTFail("Could not encode diagnostic status") }
    }
    private static func hash(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
}

/// Test-only synthetic descriptor fixture. No publication URL, file grant,
/// serializer, broker or recovery machinery; the shipping client owns each RPC.
private nonisolated struct EditingDiagnosticFiles: Sendable {
    let root: URL, sourceURL: URL, bytes: Data, source: FileHandle, stage: FileHandle
    let pages: [PageID], session: SessionID, revision: RevisionID
    private let sourceIdentity: Data, stageIdentity: Data

    init(label: String, bytes: Data, pageCount: Int) throws {
        let scratch = try physicalTestTemporaryDirectory().appendingPathComponent(".scratch/t033-t036-diagnostics", isDirectory: true)
        root = scratch.appendingPathComponent(label + "-" + UUID().uuidString, isDirectory: true)
        sourceURL = root.appendingPathComponent("source.pdf")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var input: Int32 = -1, output: Int32 = -1
        do {
            try bytes.write(to: sourceURL, options: .withoutOverwriting)
            input = Darwin.open(sourceURL.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            output = Darwin.open(root.appendingPathComponent("private-stage.pdf").path, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard input >= 0, output >= 0 else { throw OperationError(code: .verificationFailed) }
            sourceIdentity = try Self.identity(input); stageIdentity = try Self.identity(output)
            self.bytes = bytes; source = FileHandle(fileDescriptor: input, closeOnDealloc: false)
            stage = FileHandle(fileDescriptor: output, closeOnDealloc: false)
            pages = (0..<pageCount).map { _ in PageID(rawValue: UUID()) }
            session = .init(rawValue: UUID()); revision = .init(rawValue: UUID())
        } catch {
            if input >= 0 { _ = Darwin.close(input) }; if output >= 0 { _ = Darwin.close(output) }
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }
    func request(_ command: EditingCommand, phase: FoundationStagePhase) -> FoundationStageRequest {
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let operation = OperationRequest(operationID: UUID(), sessionID: session, expectedRevisionID: revision,
            command: .content(command: command), idempotencyKey: UUID())
        let descriptor = WorkerSourceDescriptor(operationID: operation.operationID, sessionID: session,
            revision: .init(revisionID: revision, contentHash: hash),
            identity: .init(resourceIdentifier: sourceIdentity, contentHash: hash), byteCount: Int64(bytes.count))
        return FoundationStageRequest(transport: .init(schemaVersion: 1, operation: operation, sources: [descriptor],
            stage: .init(stageID: UUID(), resourceIdentifier: stageIdentity, byteLimit: WorkerTransportCodec.maximumStageBytes)),
            manifest: .init(pageIDs: pages), phase: phase)
    }
    func close() throws {
        XCTAssertEqual(try Data(contentsOf: sourceURL), bytes)
        try source.close(); try stage.close(); try FileManager.default.removeItem(at: root)
    }
    static func read(_ handle: FileHandle) throws -> Data {
        var stamp = stat()
        guard fstat(handle.fileDescriptor, &stamp) == 0, stamp.st_size >= 0,
              stamp.st_size <= WorkerTransportCodec.maximumStageBytes else { throw OperationError(code: .verificationFailed) }
        var bytes = Data(count: Int(stamp.st_size))
        let count = bytes.withUnsafeMutableBytes { pread(handle.fileDescriptor, $0.baseAddress, $0.count, 0) }
        guard count == bytes.count else { throw OperationError(code: .verificationFailed) }; return bytes
    }
    private static func identity(_ fd: Int32) throws -> Data {
        var stamp = stat(); guard fstat(fd, &stamp) == 0 else { throw OperationError(code: .verificationFailed) }
        return Data([UInt64(UInt32(bitPattern: stamp.st_dev)), UInt64(stamp.st_ino)].flatMap { value in
            (0..<8).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
        })
    }
}
