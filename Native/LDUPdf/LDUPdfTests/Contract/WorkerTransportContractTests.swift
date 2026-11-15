import Foundation
import XCTest
@testable import LDUPdf

/// T012 executable RED contracts. No feature producer or permission authority
/// is inferred from admitting these metadata carriers.
@MainActor final class WorkerTransportContractTests: XCTestCase {
    func testValidTransportRetainsCanonicalCommandAndExactBindings() throws {
        let request = T012Values.request()
        let decoded = try WorkerTransportCodec.decodeRequest(JSONEncoder().encode(request))
        XCTAssertEqual(decoded, request)
        XCTAssertEqual(decoded.operation.command, request.operation.command)
        XCTAssertEqual(decoded.sources.first?.revision.revisionID, decoded.operation.expectedRevisionID)
    }

    func testVersionMissingNullAndMalformedFieldsFailClosed() throws {
        let bytes = try JSONEncoder().encode(T012Values.request())
        for version in [0, 2, Int.max] {
            assertAdmission(try T012JSON.replacing(bytes, at: ["schemaVersion"], with: version), .unsupportedFormat)
        }
        for path in [["schemaVersion"], ["operation"], ["sources"], ["stage"],
                     ["operation", "operationID"], ["sources", "0", "byteCount"]] {
            assertAdmission(try T012JSON.replacing(bytes, at: path, with: nil), .unsupportedContent)
            assertAdmission(try T012JSON.replacing(bytes, at: path, with: NSNull()), .unsupportedContent)
        }
        for malformed in [Data(), Data("{".utf8), Data("[]".utf8), Data("null".utf8)] {
            assertAdmission(malformed, .unsupportedContent)
        }
        for (path, value) in [(["schemaVersion"], "1" as Any),
                              (["sources", "0", "byteCount"], 1.5 as Any),
                              (["operation", "operationID"], "malformed" as Any)] {
            assertAdmission(try T012JSON.replacing(bytes, at: path, with: value), .unsupportedContent)
        }
    }

    func testUnknownKeysAreRefusedThroughoutNestedRequestGraph() throws {
        let bytes = try JSONEncoder().encode(T012Values.request())
        for parent in [[], ["operation"], ["operation", "sessionID"],
                       ["operation", "command", "extractPages"],
                       ["operation", "command", "extractPages", "range"],
                       ["sources", "0"], ["sources", "0", "revision"],
                       ["sources", "0", "identity"], ["stage"]] as [[String]] {
            assertAdmission(try T012JSON.replacing(bytes, at: parent + ["unrecognized"], with: true), .unsupportedContent)
        }
        for key in ["fileDescriptor", "sourcePath", "destinationURL", "bookmark", "password", "documentText"] {
            assertAdmission(try T012JSON.replacing(bytes, at: [key], with: "SYNTHETIC_FORBIDDEN"), .unsupportedContent)
        }
        assertAdmission(try T012JSON.replacing(bytes, at: ["operation", "command"],
            with: ["unsupportedCommand": [:]]), .unsupportedContent)
    }

    func testOperationSessionRevisionAndSourceHashCorrelationsAreExact() throws {
        let bytes = try JSONEncoder().encode(T012Values.request())
        for path in [["sources", "0", "operationID"], ["sources", "0", "sessionID", "rawValue"],
                     ["sources", "0", "revision", "revisionID", "rawValue"]] {
            assertAdmission(try T012JSON.replacing(bytes, at: path, with: UUID().uuidString), .revisionConflict)
        }
        assertAdmission(try T012JSON.replacing(bytes, at: ["sources", "0", "identity", "contentHash"],
            with: String(repeating: "b", count: 64)), .sourceChanged)
        assertAdmission(try T012JSON.replacing(bytes, at: ["sources"], with: []), .verificationFailed)
        // A valid extra canonical source must map to the next FD, without sorting.
        let request = T012Values.request(additionalSource: true)
        let admitted = try WorkerTransportCodec.decodeRequest(JSONEncoder().encode(request))
        XCTAssertEqual(admitted.sources.map(\.sessionID), request.sources.map(\.sessionID))
    }

    func testHashIdentityAndResourceBoundsAreAdmittedBeforeDispatch() throws {
        let bytes = try JSONEncoder().encode(T012Values.request())
        for value in ["", "not-a-hash", String(repeating: "z", count: 64)] {
            assertAdmission(try T012JSON.replacing(bytes, at: ["sources", "0", "revision", "contentHash"],
                with: value), .unsupportedContent)
        }
        assertAdmission(try T012JSON.replacing(bytes, at: ["sources", "0", "identity", "resourceIdentifier"],
            with: ""), .unsupportedContent)
        for value in [0, -1] {
            assertAdmission(try T012JSON.replacing(bytes, at: ["sources", "0", "byteCount"], with: value), .unsupportedContent)
            assertAdmission(try T012JSON.replacing(bytes, at: ["stage", "byteLimit"], with: value), .unsupportedContent)
        }
        assertAdmission(try T012JSON.replacing(bytes, at: ["sources", "0", "byteCount"],
            with: 16 * 1024 * 1024 + 1), .resourceLimit)
        assertAdmission(try T012JSON.replacing(bytes, at: ["stage", "byteLimit"],
            with: 32 * 1024 * 1024 + 1), .resourceLimit)
    }

    func testRepliesRequireExactCorrelationAndOneErrorOrStage() throws {
        let request = T012Values.request()
        let reply = WorkerTransportReply(schemaVersion: 1, operationID: request.operation.operationID,
            sessionID: request.operation.sessionID, revision: request.sources[0].revision,
            stageID: request.stage.stageID,
            stage: WorkerStageReceipt(contentHash: T012Values.hash, byteCount: 1), error: nil)
        let bytes = try JSONEncoder().encode(reply)
        let decoded = try WorkerTransportCodec.decodeReply(bytes, for: request)
        XCTAssertEqual(decoded, reply) // Metadata only; never a publication receipt.
        for path in [["operationID"], ["sessionID", "rawValue"], ["revision", "revisionID", "rawValue"], ["stageID"]] {
            assertReply(try T012JSON.replacing(bytes, at: path, with: UUID().uuidString), request, .verificationFailed)
        }
        assertReply(try T012JSON.replacing(bytes, at: ["revision", "contentHash"],
            with: String(repeating: "b", count: 64)), request, .verificationFailed)
        assertReply(try T012JSON.replacing(bytes, at: ["schemaVersion"], with: 2), request, .unsupportedFormat)
        assertReply(try T012JSON.replacing(bytes, at: ["error"], with: ["code": "cancelled"]), request, .unsupportedContent)
        assertReply(try T012JSON.replacing(bytes, at: ["stage"], with: nil), request, .unsupportedContent)
        assertReply(try T012JSON.replacing(bytes, at: ["publishedOutput"], with: true), request, .unsupportedContent)
        assertReply(try T012JSON.replacing(bytes, at: ["stage", "byteCount"], with: 32 * 1024 * 1024 + 1),
                    request, .resourceLimit)
    }

    func testLegacyRequestEncodingAndDefaultNilFieldsRemainUnchanged() throws {
        let request = T012Values.request().operation
        let bytes = try JSONEncoder().encode(request)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["schemaVersion", "operationID", "sessionID", "expectedRevisionID", "command", "idempotencyKey"])
        XCTAssertNil(request.additionalSources)
        XCTAssertNil(request.outputIntent)
        XCTAssertNil(request.consentReceipt)
        XCTAssertEqual(try JSONDecoder().decode(OperationRequest.self, from: bytes), request)
        let transport = try JSONEncoder().encode(T012Values.request())
        let keys = try XCTUnwrap(JSONSerialization.jsonObject(with: transport) as? [String: Any])
        XCTAssertEqual(Set(keys.keys), ["schemaVersion", "operation", "sources", "stage"])
    }

    private func assertAdmission(_ bytes: Data, _ code: OperationErrorCode, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try WorkerTransportCodec.decodeRequest(bytes), file: file, line: line) {
            XCTAssertEqual(($0 as? OperationError)?.code, code, file: file, line: line)
        }
    }
    private func assertReply(_ bytes: Data, _ request: WorkerTransportRequest, _ code: OperationErrorCode,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try WorkerTransportCodec.decodeReply(bytes, for: request), file: file, line: line) {
            XCTAssertEqual(($0 as? OperationError)?.code, code, file: file, line: line)
        }
    }
}

nonisolated enum T012Values {
    static let hash = String(repeating: "a", count: 64)
    static func request(identity: SourceIdentity? = nil, byteCount: Int64 = 1,
                        stageIdentity: Data = Data(repeating: 2, count: 16), additionalSource: Bool = false) -> WorkerTransportRequest {
        let session = SessionID(rawValue: UUID()), revision = RevisionID(rawValue: UUID()), operation = UUID()
        let source = identity ?? SourceIdentity(resourceIdentifier: Data(repeating: 1, count: 16), contentHash: hash)
        let extra = OperationSourceBinding(sessionID: SessionID(rawValue: UUID()), revisionID: RevisionID(rawValue: UUID()))
        let command = OperationRequest(operationID: operation, sessionID: session, expectedRevisionID: revision,
            command: .extractPages(range: OrderedPageRange(pageIDs: [PageID(rawValue: UUID())])),
            idempotencyKey: UUID(), additionalSources: additionalSource ? [extra] : [])
        var sources = [WorkerSourceDescriptor(operationID: operation, sessionID: session,
            revision: RevisionBinding(revisionID: revision, contentHash: source.contentHash), identity: source, byteCount: byteCount)]
        if additionalSource {
            sources.append(WorkerSourceDescriptor(operationID: operation, sessionID: extra.sessionID,
                revision: RevisionBinding(revisionID: extra.revisionID, contentHash: source.contentHash), identity: source, byteCount: byteCount))
        }
        return WorkerTransportRequest(schemaVersion: 1, operation: command, sources: sources,
            stage: WorkerStageDescriptor(stageID: UUID(), resourceIdentifier: stageIdentity, byteLimit: 32 * 1024 * 1024))
    }
}

/// JSON mutation only; this helper never supplies a transport receipt or a proxy.
nonisolated enum T012JSON {
    static func replacing(_ bytes: Data, at path: [String], with value: Any?) throws -> Data {
        func edit(_ object: Any, _ path: ArraySlice<String>) throws -> Any {
            guard let key = path.first else { return value ?? NSNull() }
            if var dictionary = object as? [String: Any] {
                if path.count == 1 { dictionary[key] = value }
                else { dictionary[key] = try edit(dictionary[key] ?? NSNull(), path.dropFirst()) }
                return dictionary
            }
            if var array = object as? [Any], let index = Int(key), array.indices.contains(index) {
                array[index] = try edit(array[index], path.dropFirst()); return array
            }
            throw CocoaError(.coderReadCorrupt)
        }
        return try JSONSerialization.data(withJSONObject: edit(JSONSerialization.jsonObject(with: bytes), path[...]), options: [.sortedKeys])
    }
}
