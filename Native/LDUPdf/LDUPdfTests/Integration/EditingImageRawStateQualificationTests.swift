import CoreGraphics
import Foundation
import OSLog
import XCTest
@testable import LDUPdf

/// SOURCE ONLY / UNRUN. Run serially against the ordinary signed worker.
/// The normal edit is unarmed. Only the paired refusal arms EXISTING mode 6.
@MainActor final class EditingImageRawStateQualificationTests: XCTestCase {
    private var undrained: [(T034Files, DocumentWorkerClient)] = []

    func testFourRawGraphicsStateFaultsRequirePairedControlsAndDrainedRefusal() async throws {
        // Scope this one connection's normal/fault pair, not cross-process
        // wall-clock conversion at the few-millisecond RPC entry boundary.
        let observationStarted = Date()
        let source = T038RawGSQualification.pdf()
        let files = try await T034Files.make(rotated: false, bytes: source)
        let client = DocumentWorkerClient()
        do {
            attach(source, "source.pdf", "com.adobe.pdf")
            let selected = try await files.hit(client, x: 30, y: 40)
            XCTAssertEqual(selected.token.sessionID, files.descriptor.sessionID)
            XCTAssertEqual(selected.token.revisionID, files.descriptor.revision.revisionID)
            XCTAssertEqual(selected.token.pageID, files.pages[0])
            XCTAssertEqual(selected.token.boundingQuads, [T034Fixture.quad(20, 30)])
            let command = EditingCommand.moveImage(token: selected.token, bounds: T034Fixture.quad(20, 90))
            let normalRequest = try files.request(command)
            // No qualification mode, captured candidate, source no-op or observer
            // fault may stand in for this real verified production stage.
            let normal = try await client.execute(normalRequest, credential: nil,
                                                   sources: [files.source], stages: [files.stage])
            try normal.validate(for: normalRequest)
            let output = try await files.success(normal)
            let stage = try XCTUnwrap(normal.stage)
            XCTAssertNotEqual(output, source)
            XCTAssertEqual(stage.contentHash, T034Fixture.hash(output))
            XCTAssertEqual(stage.byteCount, Int64(output.count))
            try await Task.detached { try T038RawGSQualification.checkNormal(source, output) }.value
            attach(output, "normal-verified-stage.pdf", "com.adobe.pdf")
            attach(try JSONEncoder().encode(normal), "normal-reply.json", "public.json")
            guard client.foundationDrained else { throw OperationError(code: .recoveryRequired) }
            // Reuse the SAME original/revision/token/intent, never adopt output.
            // Only the test-owned private stage is cleared after actual drain.
            try await Task.detached { try files.stage.truncate(atOffset: 0) }.value
            let empty = try await files.read(files.stage)
            XCTAssertEqual(empty, Data())
            let faultRequest = try files.request(command)
            XCTAssertEqual(faultRequest.transport.sources[0].revision, normalRequest.transport.sources[0].revision)
            XCTAssertEqual(faultRequest.transport.sources[0].identity, normalRequest.transport.sources[0].identity)
            XCTAssertNotEqual(faultRequest.transport.operation.operationID, normalRequest.transport.operation.operationID)
            client.armFoundationForQualification(try XCTUnwrap(FoundationQualificationMode(rawValue: "t034RawXObjectAddition")))
            let fault = try await client.execute(faultRequest, credential: nil,
                                                  sources: [files.source], stages: [files.stage])
            let ended = Date()
            try fault.validate(for: faultRequest)
            XCTAssertEqual(fault.error?.code, .fidelityRequiresReview)
            XCTAssertNil(fault.stage); XCTAssertNil(fault.inspection)
            XCTAssertNil(fault.imageElement); XCTAssertNil(fault.imageExtraction)
            try await files.refused(fault)
            let cleanup = try XCTUnwrap(fault.cleanup)
            try cleanup.validate(for: faultRequest)
            XCTAssertEqual(cleanup.received, 2); XCTAssertEqual(cleanup.closed, 2)
            guard client.foundationDrained else { throw OperationError(code: .recoveryRequired) }
            let terminal = try XCTUnwrap(client.lastFoundationObservationForQualification)
            let operation = faultRequest.transport.operation.operationID
            try terminal.validate(operationID: operation, processID: terminal.processID)
            XCTAssertEqual(terminal.operationID, fault.operationID)
            XCTAssertEqual(terminal.phase, .finished)
            XCTAssertTrue(terminal.nativeEntered); XCTAssertTrue(terminal.nativeBalanced)
            XCTAssertFalse(terminal.wrote); XCTAssertTrue(terminal.cleanupComplete)
            XCTAssertEqual(terminal.closePasses, 1); XCTAssertEqual(terminal.closedHandles, 2)
            XCTAssertEqual(terminal.activeNativeJobs, 0)
            XCTAssertEqual(try client.qualificationSnapshot().ownedHandleCount, 0)
            // Attach the real receipt BEFORE log collection so a missing-log or
            // permission failure remains inspectable, never a generic green 9.
            attach(try JSONEncoder().encode(fault), "fault-reply.json", "public.json")
            attach(try JSONEncoder().encode(terminal), "fault-terminal.json", "public.json")
            let scope = T038RawGSQualification.Scope(operationID: operation, processID: terminal.processID,
                started: observationStarted.timeIntervalSince1970, ended: ended.timeIntervalSince1970,
                sourceSHA256: T034Fixture.hash(source), normalSHA256: stage.contentHash)
            attach(try JSONEncoder().encode(scope), "log-scope.json", "public.json")
            var rows: [T038RawGSQualification.LogRow] = []
            // Persistence observation only, AFTER drain; no worker timer/cap is
            // changed. Each read has the exact PID/time/subsystem/category scope.
            for attempt in 0..<12 {
                rows = try await Task.detached { try T038RawGSQualification.logs(scope) }.value
                if rows.count >= 4 { break }
                if attempt < 11 { try await Task.sleep(for: .milliseconds(250)) }
            }
            attach(try JSONEncoder().encode(rows), "raw-four-observed-logs.json", "public.json")
            XCTAssertEqual(rows.count, 4, "Missing four counted RAW facts: legacy mode-6 fidelity alone is insufficient")
            XCTAssertEqual(rows.map(\.message).sorted(), T038RawGSQualification.messages.sorted())
            let finalSource = try await files.read(files.source), finalStage = try await files.read(files.stage)
            XCTAssertEqual(finalSource, source); XCTAssertEqual(finalStage, Data())
            XCTAssertTrue(client.foundationDrained)
            client.close(); try await files.close()
        } catch {
            if client.foundationDrained { client.close(); try? await files.close() }
            else {
                // Borrowed descriptors use closeOnDealloc=false. Keep both their
                // owner and the client, and leave the owned directory untouched.
                undrained.append((files, client))
                XCTFail("Undrained raw qualification: retained owned fixture/descriptors; no cleanup or adoption")
            }
            throw error
        }
    }

    private func attach(_ data: Data, _ name: String, _ type: String) {
        let value = XCTAttachment(data: data, uniformTypeIdentifier: type)
        value.name = "T038-image-raw-state-" + name; value.lifetime = .keepAlways; add(value)
    }
}

/// Literal classic-xref owned input, not an SDK writer or a rewrite of normal
/// SDK output. Neutral source GS is ACTIVE and has two ORIGINAL alias names.
private nonisolated enum T038RawGSQualification {
    struct Scope: Codable, Sendable {
        let operationID: UUID, processID: Int32
        let started: Double, ended: Double
        let sourceSHA256: String, normalSHA256: String
    }
    struct LogRow: Codable, Sendable {
        let processID: Int32, timestamp: Double, message: String
    }
    static let messages = [
        "T038_RAW_GS_CONTROL new-inactive-neutral normal=1 refused=1 code=9 target=newStateUse",
        "T038_RAW_GS_CONTROL new-active-nonneutral normal=1 refused=1 code=9 target=newNeutralGrammar",
        "T038_RAW_GS_CONTROL active-original-omission normal=1 refused=1 code=9 target=activeCounterpart",
        "T038_RAW_GS_CONTROL original-alias-split normal=1 refused=1 code=9 target=ExactAlias"
    ]
    static func logs(_ scope: Scope) throws -> [LogRow] {
        // Read only fixed sanitized qualification events. No helper process,
        // logging configuration, entitlement or privilege adjustment is used.
        let store = try OSLogStore(scope: .system)
        let predicate = NSPredicate(format: "processIdentifier == %d AND subsystem == %@ AND category == %@",
            scope.processID, "com.lad75020.LDUPdf", "T038RawGSQualification")
        let entries = try store.getEntries(with: [], at: store.position(date: Date(timeIntervalSince1970: scope.started)), matching: predicate)
        var result: [LogRow] = []
        for entry in entries {
            let timestamp = entry.date.timeIntervalSince1970
            if timestamp > scope.ended { break }
            guard timestamp >= scope.started, let row = entry as? OSLogEntryLog,
                  row.processIdentifier == scope.processID, row.subsystem == "com.lad75020.LDUPdf",
                  row.category == "T038RawGSQualification", result.count < 4,
                  messages.contains(row.composedMessage) else { throw OperationError(code: .verificationFailed) }
            result.append(.init(processID: row.processIdentifier, timestamp: timestamp, message: row.composedMessage))
        }
        return result
    }
    static func checkNormal(_ source: Data, _ candidate: Data) throws {
        let a = try T034Observation.observe(source, selectedPage: 0, safePoint: {})
        let b = try T034Observation.observe(candidate, selectedPage: 0, safePoint: {})
        guard a.pages.count == 2, b.pages.count == 2, a.images.count == 2, b.images.count == 2,
              case .dictionary(let old)? = a.pages[0].resources["ExtGState"],
              case .dictionary(let new)? = b.pages[0].resources["ExtGState"] else { throw OperationError(code: .verificationFailed) }
        XCTAssertTrue(a.images[0].defaultGraphicsNames.contains("SrcActive0"))
        XCTAssertEqual(Set(old.keys), Set(["SrcActive0", "SrcAlias0"]))
        XCTAssertEqual(try aliases(source, names: Set(old.keys)), ["SrcActive0": ["SrcActive0", "SrcAlias0"], "SrcAlias0": ["SrcActive0", "SrcAlias0"]])
        for (name, value) in old { XCTAssertTrue(T034Observation.isDefaultGraphics(value)); XCTAssertEqual(new[name], value) }
        let additions = Set(new.keys).subtracting(old.keys)
        XCTAssertEqual(additions.count, 1)
        let allAliases = try aliases(candidate, names: Set(new.keys))
        XCTAssertEqual(try aliases(candidate, names: Set(old.keys)), try aliases(source, names: Set(old.keys)))
        for name in additions {
            XCTAssertTrue(T034Observation.isDefaultGraphics(try XCTUnwrap(new[name])))
            XCTAssertTrue(b.images.contains { $0.defaultGraphicsNames.contains(name) })
            XCTAssertEqual(allAliases[name], [name])
        }
        XCTAssertEqual(b.catalog, a.catalog); XCTAssertEqual(b.info, a.info); XCTAssertEqual(b.pages[1], a.pages[1])
        XCTAssertEqual(b.pages[0].attributes, a.pages[0].attributes)
        XCTAssertEqual(b.pages[0].geometry, a.pages[0].geometry); XCTAssertEqual(b.pages[0].inheritance, a.pages[0].inheritance)
        for (name, value) in a.pages[0].resources where name != "ExtGState" { XCTAssertEqual(b.pages[0].resources[name], value) }
        let retained: (T034Observation.Layer) -> Bool = { if case .retained = $0 { true } else { false } }
        XCTAssertEqual(b.layers.filter(retained), a.layers.filter(retained))
        for index in 0..<2 {
            XCTAssertEqual(b.images[index].matrix.v, index == 0 ? [40,0,0,20,20,90] : [40,0,0,20,80,30])
            XCTAssertEqual(b.images[index].payload, a.images[index].payload); XCTAssertEqual(b.images[index].graph, a.images[index].graph)
        }
        let reference = pdf(moved: true)
        for page in 1...2 {
            XCTAssertEqual(try T038ImageRoundTripFixture.raster(candidate, page: page, scale: 1),
                           try T038ImageRoundTripFixture.raster(reference, page: page, scale: 1))
        }
    }
    private static func aliases(_ bytes: Data, names: Set<String>) throws -> [String: [String]] {
        let document = try XCTUnwrap(CGDataProvider(data: bytes as CFData).flatMap { CGPDFDocument($0) })
        defer { withExtendedLifetime(document) {} }
        let page = try XCTUnwrap(document.page(at: 1)?.dictionary)
        var resources: CGPDFDictionaryRef?, states: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(page, "Resources", &resources), let resources,
              CGPDFDictionaryGetDictionary(resources, "ExtGState", &states), let states else { throw OperationError(code: .verificationFailed) }
        var values: [String: CGPDFDictionaryRef] = [:]
        for name in names {
            var value: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(states, name, &value), let value else { throw OperationError(code: .verificationFailed) }
            values[name] = value
        }
        return values.mapValues { value in values.keys.filter { values[$0] == value }.sorted() }
    }
    static func pdf(moved: Bool = false) -> Data {
        func stream(_ bytes: Data, _ fields: String = "") -> Data {
            var data = Data("<< \(fields) /Length \(bytes.count) >>\nstream\n".utf8)
            data.append(bytes); data.append(Data("\nendstream".utf8)); return data
        }
        func image(_ bytes: Data) -> Data {
            stream(bytes, "/Type /XObject /Subtype /Image /Width 2 /Height 2 /BitsPerComponent 8 /ColorSpace /DeviceRGB /Interpolate false")
        }
        let other = "q 40 0 0 20 80 30 cm /Shared Do Q\n"
        let paint = "q 0 0 1 rg 10 120 30 20 re f Q\nq /SrcActive0 gs 40 0 0 20 20 \(moved ? 90 : 30) cm /Shared Do Q\n" + other
        let objects = [
            Data("<< /Type /Catalog /Pages 2 0 R >>".utf8),
            Data("<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] >>".utf8),
            Data("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /CropBox [0 0 200 200] /Rotate 0 /Resources << /XObject << /Shared 7 0 R /Unused 9 0 R >> /ExtGState << /SrcActive0 10 0 R /SrcAlias0 10 0 R >> >> /Contents 5 0 R >>".utf8),
            Data("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Resources << /XObject << /Shared 7 0 R /Unused 9 0 R >> >> /Contents 6 0 R >>".utf8),
            stream(Data(paint.utf8)), stream(Data(other.utf8), "/ImageReviewPrivate (raw-state-page2-canary)"),
            image(T038ImageRoundTripFixture.sourceRGB),
            Data("<< /Title (T038 raw state owned input) /Author (retained raw state canary) >>".utf8),
            image(T038ImageRoundTripFixture.unusedRGB),
            // Match the measured SDK neutral payload (no optional /Type),
            // so omission exercises the value-equal active-counterpart guard.
            Data("<< /BM /Normal /CA 1 /ca 1 >>".utf8)
        ]
        var data = Data("%PDF-1.7\n".utf8), offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(data.count); data.append(Data("\(index + 1) 0 obj\n".utf8)); data.append(object); data.append(Data("\nendobj\n".utf8))
        }
        let xref = data.count
        data.append(Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8))
        for offset in offsets { data.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        data.append(Data("trailer\n<< /Size \(objects.count + 1) /Root 1 0 R /Info 8 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return data
    }
}
