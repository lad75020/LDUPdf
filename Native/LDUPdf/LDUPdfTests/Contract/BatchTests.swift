import Foundation
import Testing
@testable import LDUPdf

@Suite("T082 batch and compression request admission")
nonisolated struct BatchTests {
    @Test func currentExtractionEnvelopeRoundTripsThroughStrictAdmission() throws {
        _ = try T082RequestWire()
    }

    @Test func closedEnvelopeRefusesUnknownCommand() throws {
        let wire = try T082RequestWire()
        try wire.refuses(["t082UnknownCommand": [String: Any]()], "unknown command has no admission")
    }

    @Test(arguments: T082BatchOperation.allCases)
    func batchAdmitsEveryDocumentedOperation(_ operation: T082BatchOperation) throws {
        let wire = try T082RequestWire(multipleSources: [.merge, .insert, .move].contains(operation))
        let command = try wire.batch(operation)
        guard try wire.admits(command, named: "Batch.submit/\(operation.rawValue)") else { return }

        // Schema admission grants no execution authority. In particular, these
        // requests carry neither credentials nor a caller-asserted removal right.
        var payload = try #require(command["batch"] as? [String: Any])
        payload["authenticatedRole"] = "owner"
        try wire.refuses(["batch": payload], "batch cannot grant itself owner authority")
        payload.removeValue(forKey: "authenticatedRole")
        var operationPayload = try #require(payload["operation"] as? [String: Any])
        var settings = try #require(operationPayload[operation.rawValue] as? [String: Any])
        settings["unrecognizedOption"] = true
        operationPayload[operation.rawValue] = settings
        payload["operation"] = operationPayload
        try wire.refuses(["batch": payload], "typed settings must reject unknown members")
    }

    @Test func batchAdmitsTwentyOrderedInputsAndRejectsDuplicateIdentities() throws {
        let inputs = T082MixedBatch.inputs
        let wire = try T082RequestWire(additionalSources: inputs.dropFirst().map(\.source))
        let request = try wire.batch(.compress, inputs: inputs)
        guard try wire.admits(request, named: "Batch.submit with 20 ordered inputs") else { return }

        var payload = try #require(request["batch"] as? [String: Any])
        var duplicate = try #require(payload["inputs"] as? [[String: Any]])
        let firstID = try #require(duplicate[0]["inputID"] as? String)
        duplicate[19]["inputID"] = firstID
        payload["inputs"] = duplicate
        try wire.refuses(["batch": payload], "duplicate input identity")
        try wire.refuses(wire.batch(.compress, inputs: []), "empty batch")
        try wire.refuses(wire.batch(.compress, inputs: Array(inputs.reversed())), "inconsistent input sequence")
    }

    @Test(arguments: T082CompressionPreset.allCases)
    func compressionAdmitsRevisionBoundPreviewSettings(_ preset: T082CompressionPreset) throws {
        let wire = try T082RequestWire()
        func request(revision: RevisionID, settings: [String: Any]) throws -> [String: Any] {
            ["compress": ["revisionID": try T082RequestWire.object(revision),
                          "settings": settings]]
        }
        let preview = try request(revision: wire.primary.revisionID, settings: preset.settings)
        guard try wire.admits(preview, named: "Compress.run/\(preset.rawValue)") else { return }

        try wire.refuses(request(revision: wire.secondary.revisionID, settings: preset.settings),
                         "preview belongs to a stale revision")
        try wire.refuses(request(revision: wire.primary.revisionID,
                                 settings: ["lossy": ["imageQuality": 1.1, "maximumImageDPI": 150]]),
                         "quality outside the normalized range")
        try wire.refuses(request(revision: wire.primary.revisionID,
                                 settings: T082CompressionPreset.lossless.settings.merging(
                                    T082CompressionPreset.lossy.settings, uniquingKeysWith: { _, lossy in lossy })),
                         "ambiguous compression mode")
    }

    @Test func currentPageMoveEnvelopeRequiresBothDocumentBindings() throws {
        let wire = try T082RequestWire(multipleSources: true)
        let selection = PageSelection(source: wire.primary, range: .init(pageIDs: [wire.page]))
        let command = DocumentCommand.pages(command: .move(source: selection, destination: wire.secondary, at: 1))
        func request(additionalSources: [OperationSourceBinding]) -> OperationRequest {
            .init(operationID: wire.control.operationID, sessionID: wire.primary.sessionID,
                  expectedRevisionID: wire.primary.revisionID, command: command,
                  idempotencyKey: wire.control.idempotencyKey, additionalSources: additionalSources)
        }
        let bound = request(additionalSources: [wire.secondary])
        let decoded = try OperationRequest.decodeStrict(from: JSONEncoder().encode(bound))
        try decoded.validate()
        #expect(decoded == bound)
        #expect(throws: OperationError(code: .revisionConflict)) {
            try request(additionalSources: []).validate()
        }
    }

    @Test func currentSchedulerStopsQueuedWorkAndRequiresFreshSubmissionAfterRecovery() async throws {
        let failing = try T082RequestWire().control
        func nextRequest() -> OperationRequest {
            .init(operationID: UUID(), sessionID: failing.sessionID, expectedRevisionID: failing.expectedRevisionID,
                  command: failing.command, idempotencyKey: UUID())
        }
        let waiting = nextRequest()
        let (release, releaseWorker) = AsyncStream<Void>.makeStream()
        defer { releaseWorker.finish() }
        let scheduler = try OperationScheduler<UUID> { request, reporter in
            _ = await reporter.report(.phaseStarted(.worker))
            if request.operationID == failing.operationID {
                var iterator = release.makeAsyncIterator()
                _ = await iterator.next()
                return SchedulerCompletion(result: .failure(OperationError(code: .workerCrashed)), drain: .recoveryRequired)
            }
            return SchedulerCompletion(result: .success(request.operationID), drain: .drained)
        }

        try await scheduler.submit(failing)
        try await scheduler.submit(waiting)
        releaseWorker.finish()
        let crash = try await scheduler.value(for: failing.operationID)
        #expect(crash == .failure(OperationError(code: .workerCrashed)))
        let blocked = await scheduler.state()
        #expect(blocked == .recoveryRequired)
        let queued = try #require(await scheduler.snapshot(for: waiting.operationID))
        #expect(queued.result == nil)
        #expect(queued.events.count == 1)
        await #expect(throws: OperationError(code: .recoveryRequired)) {
            try await scheduler.submit(nextRequest())
        }
        try await scheduler.recoverAfterUserAction { }
        let retired = try #require(await scheduler.snapshot(for: waiting.operationID))
        #expect(retired.result == .failure(OperationError(code: .recoveryRequired)))
        #expect(!retired.events.contains { event in
            if case .phaseStarted = event.kind { return true }
            return false
        })
        let fresh = nextRequest()
        let result = try await scheduler.perform(fresh)
        #expect(try result.get() == fresh.operationID)
    }

    @Test func currentSchedulerRejectsReusedIdempotencyKeyAfterCompletion() async throws {
        let control = try T082RequestWire().control
        // Real scheduler admission. The closure is an inert executor for this
        // lower-layer test, and supplies no document, batch ledger or receipt.
        let scheduler = try OperationScheduler<UUID> { request, _ in
            SchedulerCompletion(result: .success(request.operationID), drain: .drained)
        }
        let first = try await scheduler.perform(control)
        #expect(try first.get() == control.operationID)

        let duplicate = OperationRequest(operationID: UUID(), sessionID: control.sessionID,
            expectedRevisionID: control.expectedRevisionID, command: control.command,
            idempotencyKey: control.idempotencyKey)
        await #expect(throws: OperationError(code: .revisionConflict)) {
            try await scheduler.submit(duplicate)
        }
        let duplicateSnapshot = await scheduler.snapshot(for: duplicate.operationID)
        #expect(duplicateSnapshot == nil)

        let fresh = OperationRequest(operationID: UUID(), sessionID: control.sessionID,
            expectedRevisionID: control.expectedRevisionID, command: control.command, idempotencyKey: UUID())
        let result = try await scheduler.perform(fresh)
        #expect(try result.get() == fresh.operationID)
    }
}

// These spellings are T082 wire proposals. Each argument exercises the actual
// closed decoder independently. No decryption, removal or print is dispatched.
nonisolated enum T082BatchOperation: String, CaseIterable, Sendable {
    case convert, merge, split, insert, move, create, ocr, compress, print, encrypt, decrypt
    case addWatermark, removeWatermark, addBackground, removeBackground
    case addHeader, removeHeader, addFooter, removeFooter, addBates, removeBates
    case removeSupportedElement

    func settings(in wire: T082RequestWire) throws -> [String: Any] {
        let pageIDs = try T082RequestWire.object([wire.page])
        switch self {
        case .convert: return ["format": "png", "pageIDs": pageIDs]
        case .merge: return [:] // The immutable input order is the combine order.
        case .split: return ["ranges": [pageIDs]]
        case .insert, .move:
            return ["pageIDs": pageIDs, "destination": try T082RequestWire.object(wire.secondary), "at": 1]
        case .create: return ["outputMode": "singlePDF"]
        case .ocr: return ["mode": "searchable", "languages": ["en-US"], "pageIDs": pageIDs]
        case .compress: return T082CompressionPreset.lossless.settings
        case .print: return ["copies": 1, "orientation": "portrait", "pagesPerSheet": 1, "paper": "iso-a4"]
        case .encrypt: return ["requireOpeningPassword": true, "canPrint": false]
        case .decrypt: return [:] // Deferred execution. Authority is external to the request.
        case .addWatermark, .addHeader, .addFooter: return ["text": "T082 canary"]
        case .addBackground: return ["sRGB": [0.9, 0.9, 0.9]]
        case .addBates: return ["prefix": "T082-", "start": 1, "digits": 4]
        case .removeWatermark, .removeBackground, .removeHeader, .removeFooter, .removeBates:
            return ["elementID": T082RequestWire.id(81).uuidString]
        case .removeSupportedElement:
            return ["kind": "annotation", "elementID": T082RequestWire.id(82).uuidString]
        }
    }
}

nonisolated enum T082CompressionPreset: String, CaseIterable, Sendable {
    case lossless, lossy

    var settings: [String: Any] {
        switch self {
        case .lossless: return ["lossless": [String: Any]()]
        case .lossy: return ["lossy": ["imageQuality": 0.6, "maximumImageDPI": 150]]
        }
    }
}

/// Starts with an encoded current request. Only the command member changes.
/// Positive admission requires real decoding, validation and exact round-trip.
nonisolated struct T082RequestWire {
    let primary = T082MixedBatch.inputs[0].source
    let secondary = T082MixedBatch.inputs[1].source
    let page = PageID(rawValue: T082RequestWire.id(801))
    let control: OperationRequest
    private let envelope: [String: Any]

    init(multipleSources: Bool = false, additionalSources: [OperationSourceBinding] = []) throws {
        control = OperationRequest(operationID: Self.id(802), sessionID: primary.sessionID,
            expectedRevisionID: primary.revisionID, command: .extractPages(range: .init(pageIDs: [page])),
            idempotencyKey: Self.id(803), additionalSources: multipleSources ? [secondary] : additionalSources)
        let encoded = try JSONEncoder().encode(control)
        let actual = try OperationRequest.decodeStrict(from: encoded)
        try actual.validate()
        try #require(actual == control)
        envelope = try #require(Self.object(control) as? [String: Any])
    }

    func batch(_ operation: T082BatchOperation, inputs: [T082MixedBatch.Input]? = nil) throws -> [String: Any] {
        let sampleCount = operation == .merge ? 2 : 1
        let selected = inputs ?? Array(T082MixedBatch.inputs.prefix(sampleCount))
        let options = try operation.settings(in: self)
        let orderedInputs = try selected.map { input -> [String: Any] in
            ["inputID": input.id.uuidString, "sequence": input.sequence,
             "source": try Self.object(input.source),
             "outputName": operation == .merge ? "merged.pdf" : input.outputName]
        }
        let payload: [String: Any] = ["inputs": orderedInputs, "operation": [operation.rawValue: options]]
        return ["batch": payload]
    }

    func admits(_ command: [String: Any], named name: String) throws -> Bool {
        let bytes = try replacingCommand(with: command)
        let actual: OperationRequest
        do {
            actual = try OperationRequest.decodeStrict(from: bytes)
            try actual.validate()
        } catch {
            Issue.record("T082 schema-admission RED for \(name), before any runtime dispatch: \(error)")
            return false
        }
        try #require(Self.canonical(Self.object(actual)) == bytes, "Exact command and envelope round-trip")
        return true
    }

    func refuses(_ command: [String: Any], _ reason: String) throws {
        let bytes = try replacingCommand(with: command)
        do {
            let actual = try OperationRequest.decodeStrict(from: bytes)
            try actual.validate()
            Issue.record("Unexpected request admission: \(reason)")
        } catch is OperationError {}
    }

    private func replacingCommand(with command: [String: Any]) throws -> Data {
        var request = envelope
        request["command"] = command
        return try Self.canonical(request)
    }

    static func object<T: Encodable>(_ value: T) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
    }

    static func canonical(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    static func id(_ number: Int) -> UUID {
        UUID(uuidString: String(format: "82000000-0000-0000-0000-%012d", number))!
    }
}

/// Independent Q8 scenarios over the same immutable ordered selection. Only
/// input identity, binding, sequence and intent go into Batch.submit. Faults
/// and expected receipts belong to the eventual execution fixture.
nonisolated enum T082MixedBatch {
    enum Condition: String, Codable, Sendable {
        case readable, duplicateDestination, existingDestination, locked, restricted
        case unsupported, unavailableDestination, fullDestination
    }

    struct Input: Sendable {
        let sequence: Int
        let condition: Condition
        let outputName: String

        var id: UUID { T082RequestWire.id(sequence) }
        var sourceName: String { String(format: "input-%02d.pdf", sequence) }
        var source: OperationSourceBinding {
            .init(sessionID: .init(rawValue: T082RequestWire.id(100 + sequence)),
                  revisionID: .init(rawValue: T082RequestWire.id(200 + sequence)))
        }
    }

    struct Expected: Equatable, Sendable {
        enum Outcome: String, Codable, Sendable { case completed, failed, skipped, cancelled }
        enum Disposition: String, Codable, Sendable { case terminal, notStarted }
        let outcome: Outcome
        let reason: OperationErrorCode?
        let outputNames: [String]
        let disposition: Disposition

        init(_ outcome: Outcome, _ reason: OperationErrorCode? = nil, outputs: [String] = [],
             disposition: Disposition = .terminal) {
            self.outcome = outcome
            self.reason = reason
            self.outputNames = outputs
            self.disposition = disposition
        }
    }

    static let inputs: [Input] = [
        .init(sequence: 1, condition: .readable, outputName: "copy-01.pdf"),
        .init(sequence: 2, condition: .duplicateDestination, outputName: "copy-01.pdf"),
        .init(sequence: 3, condition: .existingDestination, outputName: "existing.pdf"),
        .init(sequence: 4, condition: .locked, outputName: "copy-04.pdf"),
        .init(sequence: 5, condition: .restricted, outputName: "copy-05.pdf"),
        .init(sequence: 6, condition: .unsupported, outputName: "copy-06.pdf"),
        .init(sequence: 7, condition: .unavailableDestination, outputName: "copy-07.pdf"),
        .init(sequence: 8, condition: .fullDestination, outputName: "copy-08.pdf"),
        .init(sequence: 9, condition: .readable, outputName: "copy-09.pdf"),
        .init(sequence: 10, condition: .readable, outputName: "copy-10.pdf"),
        .init(sequence: 11, condition: .readable, outputName: "copy-11.pdf"),
        .init(sequence: 12, condition: .readable, outputName: "copy-12.pdf"),
        .init(sequence: 13, condition: .readable, outputName: "copy-13.pdf"),
        .init(sequence: 14, condition: .readable, outputName: "copy-14.pdf"),
        .init(sequence: 15, condition: .readable, outputName: "copy-15.pdf"),
        .init(sequence: 16, condition: .readable, outputName: "copy-16.pdf"),
        .init(sequence: 17, condition: .readable, outputName: "copy-17.pdf"),
        .init(sequence: 18, condition: .readable, outputName: "copy-18.pdf"),
        .init(sequence: 19, condition: .readable, outputName: "copy-19.pdf"),
        .init(sequence: 20, condition: .readable, outputName: "copy-20.pdf")
    ]

    static let committedPrefix: [Expected] = [
        .init(.completed, outputs: ["copy-01.pdf"]), .init(.skipped, .nameCollision), .init(.failed, .nameCollision),
        .init(.failed, .passwordRequired), .init(.failed, .permissionDenied), .init(.skipped, .unsupportedFormat),
        .init(.failed, .destinationUnavailable), .init(.failed, .diskFull), .init(.completed, outputs: ["copy-09.pdf"])
    ]

    // In each scenario input 10 is in flight. Positions 11...20 never enter
    // the worker. Their terminal ledger rows retain that distinction.
    static let cancellation = committedPrefix + [Expected(.cancelled, .cancelled)]
        + Array(repeating: Expected(.skipped, .cancelled, disposition: .notStarted), count: 10)
    static let workerStop = committedPrefix + [Expected(.failed, .workerCrashed)]
        + Array(repeating: Expected(.skipped, .recoveryRequired, disposition: .notStarted), count: 10)

    // Explicit recovery and retry use a fresh operation/key. The test changes
    // source 11 and occupies retry-12.pdf before revalidation. Input 13 is a
    // successful fresh continuation. The old ledger and receipts stay intact.
    static let continuationWorkerEntries = [10, 13]
    static let continuation: [Int: Expected] = [
        10: .init(.completed, outputs: ["retry-10.pdf"]),
        11: .init(.failed, .sourceChanged),
        12: .init(.failed, .nameCollision),
        13: .init(.completed, outputs: ["retry-13.pdf"])
    ]

    // Both result rows must carry the same actual receipt ID for one artifact.
    static let merge: [Int: Expected] = [
        1: .init(.completed, outputs: ["merged.pdf"]), 9: .init(.completed, outputs: ["merged.pdf"])
    ]
    static let cancelledMerge = Expected(.cancelled, .cancelled)
    static let failedMerge = Expected(.failed, .nameCollision)

    // Move page A2 after B1: two private revisions commit together or neither
    // advances. A later external collision is a per-destination result.
    static let pageMoveBefore = [["A1", "A2", "A3"], ["B1", "B2"]]
    static let pageMoveAfter = [["A1", "A3"], ["B1", "A2", "B2"]]
}

/// Projection of observations from the host, worker trace and independent file
/// readback. These values carry no execution or recovery authority.
@Suite("T082 batch terminal observations")
nonisolated struct BatchObservationTests {
    @Test(arguments: T082TerminalCase.allCases)
    func batchTerminalLedgerMatchesObservedExecution(_ scenario: T082TerminalCase) throws {
        let observed = try T082Observation.read(T082BatchObservation.self, scenario.rawValue)
        #expect(observed.violations(for: scenario).isEmpty)
    }

    @Test(arguments: T082MoveCase.allCases)
    func batchMoveMatchesObservedPrivateCommitAndPublication(_ scenario: T082MoveCase) throws {
        let observed = try T082Observation.read(T082MoveObservation.self, scenario.rawValue)
        #expect(observed.violations(for: scenario).isEmpty)
    }
}

private nonisolated enum T082Observation {
    static func read<T: Decodable>(_ type: T.Type, _ scenario: String) throws -> T {
        // The successor can replace this intake with direct production observation.
        // Use the real bounded, duplicate-key-rejecting decoder for capture bytes.
        let directory = try #require(ProcessInfo.processInfo.environment["LDUPDF_T082_OBSERVATIONS"],
            "T082 observation entry missing for \(scenario): supply a capture of real batch execution")
        let url = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent(scenario + ".json")
        try #require(FileManager.default.fileExists(atPath: url.path), "T082 observation missing: \(scenario).json")
        return try WorkerTransportCodec.decode(type, Data(contentsOf: url))
    }

    struct Files: Codable, Equatable, Sendable {
        let originals: [String: String] // Fixture-relative path and independently read SHA-256
        var outputs: [String: String]
    }

    struct Receipt: Codable, Equatable, Sendable {
        let id: UUID
        let name: String
        let sha256: String
    }

    static func publicationMatches(_ receipts: [Receipt], names: Set<String>, before: Files, after: Files) -> Bool {
        Set(receipts.map(\.id)).count == receipts.count &&
        Set(receipts.map(\.name)) == names && receipts.count == names.count &&
        names.isDisjoint(with: before.outputs.keys) &&
        before.originals == after.originals &&
        Set(after.outputs.keys) == Set(before.outputs.keys).union(names) &&
        before.outputs.allSatisfy { after.outputs[$0.key] == $0.value } &&
        receipts.allSatisfy { after.outputs[$0.name] == $0.sha256 }
    }
}

nonisolated enum T082TerminalCase: String, CaseIterable, Sendable {
    case cancelTwenty, recoverAndContinueTwenty, mergeShared, mergeCancelled, mergeCollision
}

private nonisolated struct T082BatchObservation: Codable {
    typealias Expected = T082MixedBatch.Expected

    struct Row: Codable, Equatable {
        let inputID: UUID
        var outcome: Expected.Outcome
        let reason: OperationErrorCode?
        let disposition: Expected.Disposition
        var outputIDs: [UUID]
    }

    enum Aggregate: String, Codable { case success, partial, failure, cancelled }
    enum Lane: String, Codable { case ready, recoveryRequired }

    struct Snapshot: Codable, Equatable {
        let aggregate: Aggregate
        var rows: [Row]
        let receipts: [T082Observation.Receipt]
        let independentlyVerifiedOutputIDs: Set<UUID>
        let files: T082Observation.Files
        let lane: Lane
        var workerEntries: [Int] // Cumulative fixture input sequence, from worker admission
        let peakActiveInputs: Int // From paired entry/exit events on the same timeline

        func matches(_ expected: [(Int, Expected)], aggregate: Aggregate,
                     before: T082Observation.Files) -> Bool {
            let names = Set(expected.flatMap { $0.1.outputNames })
            return self.aggregate == aggregate && rows.count == expected.count &&
                independentlyVerifiedOutputIDs == Set(receipts.map(\.id)) &&
                zip(rows, expected).allSatisfy { row, pair in
                    let (sequence, result) = pair
                    return row.inputID == T082MixedBatch.inputs[sequence - 1].id &&
                        row.outcome == result.outcome && row.reason == result.reason &&
                        row.disposition == result.disposition &&
                        row.outputIDs.count == result.outputNames.count &&
                        zip(row.outputIDs, result.outputNames).allSatisfy { id, name in
                            receipts.contains { $0.id == id && $0.name == name }
                        }
                } &&
                T082Observation.publicationMatches(receipts, names: names, before: before, after: files)
        }
    }

    struct Attempt: Codable {
        let operationID: UUID
        let idempotencyKey: UUID
    }

    struct Recovery: Codable {
        let beforeUserRecovery: Snapshot // After a blocked fresh submission
        let blockedSubmission: OperationErrorCode
        let afterUserRecovery: Snapshot // After explicit recovery, before any continuation
        let beforeContinuation: T082Observation.Files
        let continuation: Attempt
        let continuationResult: Snapshot
        let retainedRows: [Row]
        let duplicate: Attempt
        let duplicateRefusal: OperationErrorCode
        let afterDuplicate: Snapshot
    }

    let attempt: Attempt
    let inputConditions: [Int: T082MixedBatch.Condition]
    let before: T082Observation.Files
    var terminal: Snapshot
    let recovery: Recovery?

    func violations(for scenario: T082TerminalCase) -> [String] {
        let inputs = T082MixedBatch.inputs
        var failures: [String] = []
        if scenario == .cancelTwenty || scenario == .recoverAndContinueTwenty {
            let cancelled = scenario == .cancelTwenty
            let expected = cancelled ? T082MixedBatch.cancellation : T082MixedBatch.workerStop
            if inputConditions != Dictionary(uniqueKeysWithValues: inputs.map { ($0.sequence, $0.condition) }) ||
                Set(before.originals.keys) != Set(inputs.map(\.sourceName)) || Set(before.outputs.keys) != ["existing.pdf"] {
                failures.append("20 selected originals, fixture conditions and the pre-existing collision")
            }
            if !terminal.matches(Array(zip(inputs.map(\.sequence), expected)),
                                 aggregate: cancelled ? .cancelled : .partial, before: before) {
                failures.append("ordered terminal ledger, aggregate and committed receipts")
            }
            let entries = terminal.workerEntries
            if terminal.peakActiveInputs != 1 || entries != Array(Set(entries)).sorted() ||
                ![1, 9, 10].allSatisfy(entries.contains) || entries.first != 1 || entries.last != 10 {
                failures.append("serial dispatch through input 10 only")
            }
            if terminal.lane != (cancelled ? .ready : .recoveryRequired) {
                failures.append("lane state after interruption")
            }
            if !cancelled { failures += recoveryViolations() }
            return failures
        }

        let sequences = [1, 9]
        let expected: [(Int, Expected)]
        let aggregate: Aggregate
        switch scenario {
        case .mergeShared:
            expected = T082MixedBatch.merge.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
            aggregate = .success
        case .mergeCancelled:
            expected = sequences.map { ($0, T082MixedBatch.cancelledMerge) }
            aggregate = .cancelled
        case .mergeCollision:
            expected = sequences.map { ($0, T082MixedBatch.failedMerge) }
            aggregate = .failure
        default:
            return ["unexpected merge scenario"]
        }
        let existing: Set<String> = scenario == .mergeCollision ? ["merged.pdf"] : []
        if Set(before.originals.keys) != Set(sequences.map { inputs[$0 - 1].sourceName }) ||
            Set(before.outputs.keys) != existing || !terminal.matches(expected, aggregate: aggregate, before: before) {
            failures.append("consistent merge rows and one shared receipt on success")
        }
        return failures
    }

    private func recoveryViolations() -> [String] {
        guard let recovery else { return ["explicit recovery, continuation and duplicate-key observations"] }
        var failures: [String] = []
        let ready = recovery.afterUserRecovery
        if recovery.blockedSubmission != .recoveryRequired || recovery.beforeUserRecovery != terminal ||
            ready.lane != .ready || ready.rows != terminal.rows || ready.aggregate != terminal.aggregate ||
            ready.receipts != terminal.receipts ||
            ready.independentlyVerifiedOutputIDs != terminal.independentlyVerifiedOutputIDs || ready.files != terminal.files ||
            ready.workerEntries != terminal.workerEntries || ready.peakActiveInputs != terminal.peakActiveInputs {
            failures.append("suspended lane and no replay across explicit recovery")
        }
        let retry = recovery.continuationResult
        let retryBase = recovery.beforeContinuation
        let changedSource = T082MixedBatch.inputs[10].sourceName
        if Set(retryBase.originals.keys) != Set(ready.files.originals.keys) ||
            retryBase.originals[changedSource] == ready.files.originals[changedSource] ||
            !ready.files.originals.allSatisfy({ $0.key == changedSource || retryBase.originals[$0.key] == $0.value }) ||
            Set(retryBase.outputs.keys) != Set(ready.files.outputs.keys).union(["retry-12.pdf"]) ||
            !ready.files.outputs.allSatisfy({ retryBase.outputs[$0.key] == $0.value }) {
            failures.append("source 11 changed and only retry destination 12 newly occupied")
        }
        let expected = T082MixedBatch.continuation.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        if recovery.continuation.operationID == attempt.operationID ||
            recovery.continuation.idempotencyKey == attempt.idempotencyKey ||
            !retry.matches(expected, aggregate: .partial, before: retryBase) ||
            retry.workerEntries != ready.workerEntries + T082MixedBatch.continuationWorkerEntries ||
            retry.peakActiveInputs != 1 || retry.lane != .ready || recovery.retainedRows != terminal.rows ||
            !Set(terminal.receipts.map(\.id)).isDisjoint(with: retry.receipts.map(\.id)) {
            failures.append("fresh revalidated continuation, receipt identities and retained old rows")
        }
        if recovery.duplicate.operationID == recovery.continuation.operationID ||
            recovery.duplicate.operationID == attempt.operationID ||
            recovery.duplicate.idempotencyKey != recovery.continuation.idempotencyKey ||
            recovery.duplicateRefusal != .revisionConflict || recovery.afterDuplicate != retry {
            failures.append("duplicate key refused without new dispatch or publication")
        }
        return failures
    }
}

nonisolated enum T082MoveCase: String, CaseIterable, Sendable {
    case moveCommitted, moveCancelledBeforeCommit, movePartialPublication
}

private nonisolated struct T082MoveObservation: Codable {
    struct Revision: Codable, Equatable {
        let sessionID: SessionID
        let revisionID: RevisionID
        let parentRevisionID: RevisionID?
        let pageMarkers: [String] // Independently read from each private revision's PDF
        let sha256: String
    }

    struct Publication: Codable {
        let sessionID: SessionID
        let revisionID: RevisionID
        let selectedName: String
        let receipt: T082Observation.Receipt?
        let failure: OperationErrorCode?
    }

    let beforeRevisions: [Revision] // Source then destination, in one observation of the store
    var afterRevisions: [Revision]
    var privateCommits: [[RevisionID]] // Ordered revision IDs observed at each store commit
    let before: T082Observation.Files
    let after: T082Observation.Files
    let failure: OperationErrorCode?
    let publications: [Publication]

    func violations(for scenario: T082MoveCase) -> [String] {
        guard beforeRevisions.map(\.pageMarkers) == T082MixedBatch.pageMoveBefore,
              Set(beforeRevisions.map(\.sessionID)).count == 2,
              Set(before.originals.keys) == ["a.pdf", "b.pdf"] else { return ["two original move documents"] }
        if scenario == .moveCancelledBeforeCommit {
            guard failure == .cancelled, afterRevisions == beforeRevisions,
                  privateCommits.isEmpty, publications.isEmpty, after == before else { return ["neither private revision advances on cancellation"] }
            return []
        }
        guard failure == nil, afterRevisions.map(\.pageMarkers) == T082MixedBatch.pageMoveAfter,
              afterRevisions.map(\.sessionID) == beforeRevisions.map(\.sessionID),
              Set(afterRevisions.map(\.revisionID)).count == 2,
              privateCommits == [afterRevisions.map(\.revisionID)],
              Set(afterRevisions.map(\.revisionID)).isDisjoint(with: beforeRevisions.map(\.revisionID)),
              zip(beforeRevisions, afterRevisions).allSatisfy({ base, revised in
                  revised.parentRevisionID == base.revisionID
              }) else {
            return ["both new private revisions and exact moved page order"]
        }
        let names = ["moved-a.pdf", "moved-b.pdf"]
        let partial = scenario == .movePartialPublication
        guard Set(before.outputs.keys) == (partial ? ["moved-b.pdf"] : []),
              publications.map(\.selectedName) == names,
              zip(publications, afterRevisions).allSatisfy({ publication, revision in
                  publication.sessionID == revision.sessionID && publication.revisionID == revision.revisionID &&
                  (publication.receipt == nil || publication.receipt?.sha256 == revision.sha256)
              }),
              publications[0].failure == nil, publications[0].receipt?.name == names[0],
              publications[1].failure == (partial ? .nameCollision : nil),
              publications[1].receipt?.name == (partial ? nil : names[1]),
              T082Observation.publicationMatches(publications.compactMap(\.receipt),
                  names: Set(partial ? [names[0]] : names), before: before, after: after) else {
            return ["per-destination Save As outcomes and original/collision bytes"]
        }
        return []
    }
}

@Suite("T082 synthetic observation oracle calibration")
nonisolated struct BatchObservationCalibrationTests {
    @Test func cancellationOracleAcceptsTwentyRowsAndDetectsOrderReceiptsAndReplay() throws {
        typealias Row = T082BatchObservation.Row
        let a = T082Observation.Receipt(id: T082RequestWire.id(901), name: "copy-01.pdf", sha256: "copy-a")
        let b = T082Observation.Receipt(id: T082RequestWire.id(909), name: "copy-09.pdf", sha256: "copy-b")
        let before = T082Observation.Files(
            originals: Dictionary(uniqueKeysWithValues: T082MixedBatch.inputs.map { ($0.sourceName, "source-\($0.sequence)") }),
            outputs: ["existing.pdf": "occupied"])
        let rows: [Row] = [
            .init(inputID: T082RequestWire.id(1), outcome: .completed, reason: nil, disposition: .terminal, outputIDs: [a.id]),
            .init(inputID: T082RequestWire.id(2), outcome: .skipped, reason: .nameCollision, disposition: .terminal, outputIDs: []),
            .init(inputID: T082RequestWire.id(3), outcome: .failed, reason: .nameCollision, disposition: .terminal, outputIDs: []),
            .init(inputID: T082RequestWire.id(4), outcome: .failed, reason: .passwordRequired, disposition: .terminal, outputIDs: []),
            .init(inputID: T082RequestWire.id(5), outcome: .failed, reason: .permissionDenied, disposition: .terminal, outputIDs: []),
            .init(inputID: T082RequestWire.id(6), outcome: .skipped, reason: .unsupportedFormat, disposition: .terminal, outputIDs: []),
            .init(inputID: T082RequestWire.id(7), outcome: .failed, reason: .destinationUnavailable, disposition: .terminal, outputIDs: []),
            .init(inputID: T082RequestWire.id(8), outcome: .failed, reason: .diskFull, disposition: .terminal, outputIDs: []),
            .init(inputID: T082RequestWire.id(9), outcome: .completed, reason: nil, disposition: .terminal, outputIDs: [b.id]),
            .init(inputID: T082RequestWire.id(10), outcome: .cancelled, reason: .cancelled, disposition: .terminal, outputIDs: [])
        ] + (11...20).map {
            Row(inputID: T082RequestWire.id($0), outcome: .skipped, reason: .cancelled, disposition: .notStarted, outputIDs: [])
        }
        let conditions = Dictionary(uniqueKeysWithValues: T082MixedBatch.inputs.map { ($0.sequence, $0.condition) })
        let after = T082Observation.Files(originals: before.originals,
            outputs: ["existing.pdf": "occupied", "copy-01.pdf": "copy-a", "copy-09.pdf": "copy-b"])
        let terminal = T082BatchObservation.Snapshot(aggregate: .cancelled, rows: rows, receipts: [a, b],
            independentlyVerifiedOutputIDs: [a.id, b.id], files: after, lane: .ready,
            workerEntries: [1, 4, 8, 9, 10], peakActiveInputs: 1)
        let synthetic = T082BatchObservation(attempt: .init(operationID: T082RequestWire.id(910),
            idempotencyKey: T082RequestWire.id(911)), inputConditions: conditions,
            before: before, terminal: terminal, recovery: nil)
        let bytes = try JSONEncoder().encode(synthetic)
        let decoded = try WorkerTransportCodec.decode(T082BatchObservation.self, bytes)
        #expect(decoded.violations(for: .cancelTwenty).isEmpty)

        // A known key duplicated at the capture boundary is a production-codec
        // refusal even though Foundation's normal Codable can read the shape.
        var duplicateKey = Data(#"{"inputConditions":{},"#.utf8)
        duplicateKey.append(contentsOf: bytes.dropFirst())
        #expect(throws: OperationError(code: .unsupportedContent)) {
            try WorkerTransportCodec.decode(T082BatchObservation.self, duplicateKey)
        }

        var reordered = decoded
        reordered.terminal.rows.swapAt(1, 2)
        #expect(reordered.violations(for: .cancelTwenty) == ["ordered terminal ledger, aggregate and committed receipts"])
        var wrongReceipt = decoded
        wrongReceipt.terminal.rows[0].outputIDs = [b.id]
        #expect(wrongReceipt.violations(for: .cancelTwenty) == ["ordered terminal ledger, aggregate and committed receipts"])
        var dispatchedAfterCancel = decoded
        dispatchedAfterCancel.terminal.workerEntries.append(11)
        #expect(dispatchedAfterCancel.violations(for: .cancelTwenty) == ["serial dispatch through input 10 only"])
    }

    @Test func moveOracleAcceptsJointCommitAndDetectsSeparateCommits() {
        typealias Revision = T082MoveObservation.Revision
        let a = SessionID(rawValue: T082RequestWire.id(920))
        let b = SessionID(rawValue: T082RequestWire.id(921))
        let baseA = RevisionID(rawValue: T082RequestWire.id(922))
        let baseB = RevisionID(rawValue: T082RequestWire.id(923))
        let newA = RevisionID(rawValue: T082RequestWire.id(924))
        let newB = RevisionID(rawValue: T082RequestWire.id(925))
        let before = T082Observation.Files(originals: ["a.pdf": "a-source", "b.pdf": "b-source"],
                                           outputs: ["moved-b.pdf": "collision"])
        let after = T082Observation.Files(originals: before.originals,
                                          outputs: ["moved-a.pdf": "a-copy", "moved-b.pdf": "collision"])
        var observation = T082MoveObservation(
            beforeRevisions: [Revision(sessionID: a, revisionID: baseA, parentRevisionID: nil,
                                       pageMarkers: ["A1", "A2", "A3"], sha256: "a-source"),
                              Revision(sessionID: b, revisionID: baseB, parentRevisionID: nil,
                                       pageMarkers: ["B1", "B2"], sha256: "b-source")],
            afterRevisions: [Revision(sessionID: a, revisionID: newA, parentRevisionID: baseA,
                                      pageMarkers: ["A1", "A3"], sha256: "a-copy"),
                             Revision(sessionID: b, revisionID: newB, parentRevisionID: baseB,
                                      pageMarkers: ["B1", "A2", "B2"], sha256: "b-copy")],
            privateCommits: [[newA, newB]], before: before, after: after, failure: nil,
            publications: [.init(sessionID: a, revisionID: newA, selectedName: "moved-a.pdf",
                receipt: .init(id: T082RequestWire.id(926), name: "moved-a.pdf", sha256: "a-copy"), failure: nil),
                .init(sessionID: b, revisionID: newB, selectedName: "moved-b.pdf", receipt: nil, failure: .nameCollision)])
        #expect(observation.violations(for: .movePartialPublication).isEmpty)
        observation.privateCommits = [[newA], [newB]]
        #expect(observation.violations(for: .movePartialPublication) == ["both new private revisions and exact moved page order"])
    }
}
