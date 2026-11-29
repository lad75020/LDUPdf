import Foundation
import Testing
@testable import LDUPdf

@Suite("T083 batch values and legacy containment")
nonisolated struct BatchValuesTests {
    @Test func typedIntentsRequireExactOrderedBindings() throws {
        let inputs = try Self.inputs()
        let first = inputs[0].source
        let second = inputs[1].source
        let third = inputs[2].source
        let batch = try BatchRequest(inputs: Array(inputs.prefix(2)), operation: .compress(.lossless))
        let command = DocumentCommand.batch(batch)
        try Self.roundTrip(Self.request(command, primary: first, additional: [second]))
        let conflict = OperationError(code: .revisionConflict)
        #expect(throws: conflict) { try Self.request(command, primary: first, additional: [second, third]).validate() }
        #expect(throws: conflict) { try Self.request(command, primary: second, additional: [first]).validate() }
        #expect(throws: conflict) { try BatchRequest(inputs: Array(inputs.prefix(2).reversed()), operation: .merge) }

        let duplicateInput = try JobInput(inputID: inputs[0].inputID, sequence: 2, source: second, outputName: "b.pdf")
        #expect(throws: conflict) { try BatchRequest(inputs: [inputs[0], duplicateInput], operation: .decrypt) }
        let duplicateSession = try JobInput(inputID: UUID(), sequence: 2,
            source: .init(sessionID: first.sessionID, revisionID: second.revisionID), outputName: "b.pdf")
        #expect(throws: conflict) { try BatchRequest(inputs: [inputs[0], duplicateSession], operation: .decrypt) }
        #expect(throws: OperationError(code: .unsupportedContent)) {
            try JobInput(inputID: UUID(), sequence: 1, source: first, outputName: "../copy.pdf")
        }

        let move = try BatchRequest(inputs: [inputs[0]],
            operation: .move(pageIDs: [Self.page], destination: second, at: 1))
        try Self.roundTrip(Self.request(.batch(move), primary: first, additional: [second]))
        #expect(throws: conflict) { try Self.request(.batch(move), primary: first).validate() }
        #expect(throws: conflict) {
            try BatchRequest(inputs: [inputs[0]], operation: .insert(pageIDs: [Self.page], destination: first, at: 0))
        }

        let lossy = try LossyCompressionSettings(imageQuality: 0.6, maximumImageDPI: 150)
        let compression = DocumentCommand.compress(.init(revisionID: first.revisionID, settings: .lossy(lossy)))
        try Self.roundTrip(Self.request(compression, primary: first))
        #expect(throws: conflict) { try Self.request(compression, primary: second).validate() }
        #expect(throws: conflict) { try Self.request(compression, primary: first, additional: [second]).validate() }

        let printSettings = try Self.printSettings()
        let print = try PrintRequest(selections: [
            .init(source: first, pageIDs: [Self.page]),
            .init(source: second, pageIDs: [Self.page])
        ], settings: printSettings)
        try Self.roundTrip(Self.request(.print(print), primary: first, additional: [second]))
        #expect(throws: conflict) { try Self.request(.print(print), primary: first, additional: [third]).validate() }
        #expect(throws: conflict) { try Self.request(.print(print), primary: second, additional: [first]).validate() }
        #expect(throws: conflict) { try PrintRequest(selections: [print.selections[0], print.selections[0]], settings: printSettings) }
    }

    @Test func strictSettingsAndNestedEvidenceFieldsAreRefused() throws {
        let unsupported = OperationError(code: .unsupportedContent)
        #expect(throws: unsupported) { try LossyCompressionSettings(imageQuality: .nan, maximumImageDPI: 150) }
        #expect(throws: unsupported) { try LossyCompressionSettings(imageQuality: 0.6, maximumImageDPI: 0) }
        #expect(throws: unsupported) { try PrintSettings(copies: 0, paper: .a4, orientation: .portrait, pagesPerSheet: .one) }
        #expect(throws: unsupported) {
            try PrintSelection(source: Self.inputs()[0].source, pageIDs: [Self.page, Self.page])
        }
        #expect(throws: unsupported) { try BatchOperation.addBackground(sRGB: [1, 0, 2]).validate() }
        #expect(throws: unsupported) { try BatchOperation.addBates(prefix: "A-", start: 100, digits: 2).validate() }
        #expect(throws: unsupported) { try BatchOperation.split(ranges: [[Self.page], [Self.page]]).validate() }

        let wire = try T082RequestWire()
        let revision = try T082RequestWire.object(wire.primary.revisionID)
        let invalidCompressionSettings: [[String: Any]] = [
            ["lossless": NSNull()], ["lossless": ["receipt": "claimed"]],
            ["lossy": ["imageQuality": 0.5, "maximumImageDPI": 150.5]],
            ["lossy": ["imageQuality": 0.5, "maximumImageDPI": 150, "verified": true]],
            ["lossy": ["imageQuality": 0.5]]
        ]
        for settings in invalidCompressionSettings {
            try wire.refuses(["compress": ["revisionID": revision, "settings": settings]], "strict compression shape")
        }
        let selection: [String: Any] = [
            "source": try T082RequestWire.object(wire.primary),
            "pageIDs": try T082RequestWire.object([wire.page])
        ]
        var printSettings: [String: Any] = [
            "copies": 2, "paper": "iso-a4", "orientation": "portrait", "pagesPerSheet": 2
        ]
        try wire.refuses(["print": ["selections": [selection], "settings": printSettings, "handoff": true]],
                         "preview cannot submit")
        printSettings["pagesPerSheet"] = 3
        try wire.refuses(["print": ["selections": [selection], "settings": printSettings]], "unknown N-up setting")

        let command = try wire.batch(.compress)
        var payload = try #require(command["batch"] as? [String: Any])
        var inputs = try #require(payload["inputs"] as? [[String: Any]])
        inputs[0]["source"] = ["sessionID": try T082RequestWire.object(wire.primary.sessionID),
                              "revisionID": revision, "sourceGrant": "claimed"]
        payload["inputs"] = inputs
        try wire.refuses(["batch": payload], "unknown nested source field")
        payload = try #require(command["batch"] as? [String: Any])
        payload["results"] = [["receiptID": UUID().uuidString, "verified": true]]
        try wire.refuses(["batch": payload], "results cannot be supplied by a request")

        var envelope = try #require(T082RequestWire.object(wire.control) as? [String: Any])
        envelope["command"] = command
        envelope["additionalSources"] = []
        #expect(throws: unsupported) { try OperationRequest.decodeStrict(from: T082RequestWire.canonical(envelope)) }
        envelope.removeValue(forKey: "additionalSources")
        envelope["outputIntent"] = NSNull()
        #expect(throws: unsupported) { try OperationRequest.decodeStrict(from: T082RequestWire.canonical(envelope)) }
        envelope.removeValue(forKey: "outputIntent")
        let valid = try T082RequestWire.canonical(envelope)
        var duplicate = Data(#"{"command":{},"#.utf8)
        duplicate.append(contentsOf: valid.dropFirst())
        #expect(throws: unsupported) { try OperationRequest.decodeStrict(from: duplicate) }
    }

    @Test func twentyInputsKeepOrderedMixedResultsAndCommittedCopies() throws {
        let job = try Self.job(operation: .compress(.lossless), inputs: Self.inputs())
        let receipts = try [0, 8].map { try Self.receipt(job, at: $0) }
        let prefix: [FileResult.Outcome] = [
            .completed(.published([receipts[0]])), .skipped(.nameCollision, disposition: .evaluated),
            .failed(.nameCollision, committed: []), .failed(.passwordRequired, committed: []),
            .failed(.permissionDenied, committed: []), .skipped(.unsupportedFormat, disposition: .evaluated),
            .failed(.destinationUnavailable, committed: []), .failed(.diskFull, committed: []),
            .completed(.published([receipts[1]]))
        ]
        let laterCopies = try (9..<20).map { try Self.receipt(job, at: $0) }
        let mixed = Self.rows(job, prefix + laterCopies.map { .completed(.published([$0])) })
        let ledger = try BatchLedger(job: job, results: mixed)
        #expect(ledger.results.map(\.inputID) == job.inputs.map(\.inputID))
        #expect(ledger.results.count == 20)
        #expect(ledger.committedOutputs == receipts + laterCopies)
        #expect(ledger.aggregate == .partial)

        let cancellation = Self.rows(job, prefix + [.cancelled(committed: [])]
            + Array(repeating: .skipped(.cancelled, disposition: .notStarted), count: 10))
        let cancelled = try BatchLedger(job: job, results: cancellation)
        #expect(cancelled.aggregate == .cancelled)
        #expect(cancelled.committedOutputs == receipts)
        let workerStop = Self.rows(job, prefix + [.failed(.workerCrashed, committed: [])]
            + Array(repeating: .skipped(.recoveryRequired, disposition: .notStarted), count: 10))
        let stopped = try BatchLedger(job: job, results: workerStop)
        #expect(stopped.aggregate == .partial)
        #expect(stopped.committedOutputs == receipts)
        let skippedBeforeStart = Self.rows(job, Array(repeating: .skipped(.cancelled, disposition: .notStarted), count: 20))
        #expect(try BatchLedger(job: job, results: skippedBeforeStart).aggregate == .cancelled)

        var afterStop = workerStop
        afterStop[10] = mixed[10]
        #expect(throws: OperationError(code: .verificationFailed)) { try BatchLedger(job: job, results: afterStop) }
    }

    @Test func ledgerRejectsMissingDuplicateForeignAndUnverifiedResults() throws {
        let job = try Self.job(operation: .compress(.lossless), inputs: Array(Self.inputs().prefix(2)))
        let first = try Self.receipt(job, at: 0)
        let rows = Self.rows(job, [.completed(.published([first])), .skipped(.nameCollision, disposition: .evaluated)])
        let conflict = OperationError(code: .revisionConflict)
        #expect(throws: conflict) { try BatchLedger(job: job, results: [rows[0]]) }
        #expect(throws: conflict) { try BatchLedger(job: job, results: [rows[0], rows[0]]) }
        #expect(throws: conflict) { try BatchLedger(job: job, results: Array(rows.reversed())) }
        let wrongJob = FileResult(jobID: UUID(), inputID: rows[1].inputID, outcome: rows[1].outcome)
        #expect(throws: conflict) { try BatchLedger(job: job, results: [rows[0], wrongJob]) }
        let unknownInput = FileResult(jobID: job.jobID, inputID: UUID(), outcome: rows[1].outcome)
        #expect(throws: conflict) { try BatchLedger(job: job, results: [rows[0], unknownInput]) }

        let aliased = try BatchOutputReceipt(receiptID: UUID(), jobID: job.jobID, inputIDs: [rows[1].inputID],
            name: job.inputs[1].outputName, identity: first.identity, byteCount: first.byteCount)
        let reused = try Self.receipt(job, at: 1, receiptID: first.receiptID)
        let invalid = OperationError(code: .verificationFailed)
        for outputs in [[], [first], [aliased], [reused]] as [[BatchOutputReceipt]] {
            let claims = Self.rows(job, [.completed(.published([first])), .completed(.published(outputs))])
            #expect(throws: invalid) { try BatchLedger(job: job, results: claims) }
        }
        let unresolvedReview = FileResult(jobID: job.jobID, inputID: rows[0].inputID,
            outcome: .completed(.published([first])), warnings: [.fidelityRequiresReview])
        #expect(throws: invalid) { try BatchLedger(job: job, results: [unresolvedReview, rows[1]]) }
        let failed = Self.rows(job, [.failed(.fidelityRequiresReview, committed: []), .failed(.diskFull, committed: [])])
        #expect(try BatchLedger(job: job, results: failed).aggregate == .failure)
        let lateFailure = Self.rows(job, [.failed(.recoveryRequired, committed: [first]),
                                        .skipped(.recoveryRequired, disposition: .notStarted)])
        #expect(try BatchLedger(job: job, results: lateFailure).aggregate == .partial)
        #expect(try BatchLedger(job: job, results: lateFailure).committedOutputs == [first])
    }

    @Test func mergeRequiresOneSharedReceiptOrOneConsistentTerminalDisposition() throws {
        let inputs = try Self.inputs().prefix(2).map {
            try JobInput(inputID: $0.inputID, sequence: $0.sequence, source: $0.source, outputName: "merged.pdf")
        }
        let job = try Self.job(operation: .merge, inputs: inputs)
        let receipt = try Self.receipt(job, at: 0, inputIDs: inputs.map(\.inputID))
        let success: FileResult.Outcome = .completed(.published([receipt]))
        let ledger = try BatchLedger(job: job, results: Self.rows(job, [success, success]))
        #expect(ledger.aggregate == .success)
        #expect(ledger.committedOutputs == [receipt])
        #expect(ledger.results.allSatisfy { $0.committedOutputs == [receipt] })

        let conflicting = try BatchOutputReceipt(receiptID: receipt.receiptID, jobID: job.jobID,
            inputIDs: receipt.inputIDs, name: receipt.name, identity: receipt.identity, byteCount: receipt.byteCount + 1)
        let wrongInputOrder = try Self.receipt(job, at: 0, inputIDs: Array(receipt.inputIDs.reversed()))
        let invalidOutcomes: [[FileResult.Outcome]] = [
            [success, .completed(.published([conflicting]))],
            Array(repeating: .completed(.published([wrongInputOrder])), count: 2),
            [success, .failed(.nameCollision, committed: [])]
        ]
        for outcomes in invalidOutcomes {
            #expect(throws: OperationError(code: .verificationFailed)) {
                try BatchLedger(job: job, results: Self.rows(job, outcomes))
            }
        }

        let failed: FileResult.Outcome = .failed(.nameCollision, committed: [])
        #expect(try BatchLedger(job: job, results: Self.rows(job, [failed, failed])).aggregate == .failure)
        let cancelled: FileResult.Outcome = .cancelled(committed: [])
        #expect(try BatchLedger(job: job, results: Self.rows(job, [cancelled, cancelled])).aggregate == .cancelled)
    }

    @Test func printRecordsNativeAcceptanceSeparatelyFromPublication() throws {
        let settings = try Self.printSettings()
        let job = try Self.job(operation: .print(settings), inputs: Array(Self.inputs().prefix(2)))
        let selection = try PrintSelection(source: job.inputs[0].source, pageIDs: [Self.page])
        let acceptance = BatchPrintAcceptance(submissionID: UUID(), jobID: job.jobID, inputID: job.inputs[0].inputID,
            selection: selection, settings: settings)
        let accepted: FileResult.Outcome = .completed(.printAccepted(acceptance))
        let cancelled: FileResult.Outcome = .skipped(.cancelled, disposition: .notStarted)
        let ledger = try BatchLedger(job: job, results: Self.rows(job, [accepted, cancelled]))
        #expect(ledger.aggregate == .cancelled)
        #expect(ledger.committedOutputs.isEmpty)
        #expect(ledger.results[0].outcome == accepted)

        let receipt = try Self.receipt(job, at: 0)
        let invalid = OperationError(code: .verificationFailed)
        #expect(throws: invalid) {
            try BatchLedger(job: job, results: Self.rows(job, [.completed(.published([receipt])), cancelled]))
        }
        #expect(throws: invalid) {
            try BatchLedger(job: job, results: Self.rows(job, [accepted, accepted]))
        }
    }

    @Test func pageCommandsRoundTripDistinctSelectionsInEachBoundRevision() throws {
        let base = try Array(Self.inputs().prefix(3))
        let pages = [Self.page, PageID(rawValue: UUID())]
        let selected = try zip(base, pages).map { input, page in
            try JobInput(inputID: input.inputID, sequence: input.sequence, source: input.source,
                         outputName: input.outputName, selection: .pages([page]))
        }
        let ranges = try zip(base, pages).map { input, page in
            try JobInput(inputID: input.inputID, sequence: input.sequence, source: input.source,
                         outputName: input.outputName, selection: .ranges([[page]]))
        }
        let operations: [BatchOperation] = [.convert(format: .png),
            .insert(destination: base[2].source, at: 1), .move(destination: base[2].source, at: 1),
            .ocr(mode: .searchable, languages: ["en-US"]), .split()]
        for operation in operations {
            let inputs: [JobInput]
            if case .split = operation { inputs = ranges } else { inputs = selected }
            let job = try Self.job(operation: operation, inputs: inputs)
            let decoded = try OperationRequest.decodeStrict(from: JSONEncoder().encode(job.request))
            #expect(decoded == job.request)
            let intent = try BatchJob(request: decoded, createdAt: job.createdAt).intent
            #expect(intent.inputs.map(\.source) == Array(base.prefix(2)).map(\.source))
            #expect(intent.inputs.map { intent.selection(for: $0.inputID) } == inputs.map(\.selection))
            let wrongRevision = OperationSourceBinding(sessionID: base[1].source.sessionID,
                                                       revisionID: base[0].source.revisionID)
            let wrongBindings = [wrongRevision] + (operation.destination.map { [$0] } ?? [])
            #expect(throws: OperationError(code: .revisionConflict)) {
                try Self.request(decoded.command, primary: base[0].source, additional: wrongBindings).validate()
            }
        }

        let invalid = OperationError(code: .unsupportedContent)
        #expect(throws: invalid) {
            try BatchRequest(inputs: [selected[0], base[1]], operation: .convert(format: .png))
        }
        #expect(throws: invalid) {
            try BatchRequest(inputs: Array(base.prefix(2)), operation: .convert(format: .png, pageIDs: pages))
        }
        #expect(throws: invalid) {
            try BatchRequest(inputs: [selected[0]], operation: .convert(format: .png, pageIDs: [pages[0]]))
        }
        #expect(throws: invalid) { try BatchRequest(inputs: ranges, operation: .convert(format: .png)) }

        let wire = try T082RequestWire()
        let command = try wire.batch(.convert)
        #expect(try wire.admits(command, named: "legacy single-input selection"))
        var payload = try #require(command["batch"] as? [String: Any])
        var inputs = try #require(payload["inputs"] as? [[String: Any]])
        inputs[0]["pageIDs"] = NSNull()
        payload["inputs"] = inputs
        try wire.refuses(["batch": payload], "explicit null is not an omitted input selection")
        inputs[0]["pageIDs"] = try T082RequestWire.object([Self.page])
        payload["inputs"] = inputs
        try wire.refuses(["batch": payload], "input and legacy selections are mutually exclusive")
    }

    @Test func pairedMoveRetainsOnlyReceiptsForTheExactCommittedRevisions() throws {
        let inputs = try Self.inputs()
        let destination = inputs[1].source
        let job = try Self.job(operation: .move(pageIDs: [Self.page], destination: destination, at: 1),
                               inputs: [inputs[0]])
        let source = job.inputs[0].source
        let retained = PageID(rawValue: UUID())
        let adjacent = PageID(rawValue: UUID())
        let inserted = PageID(rawValue: UUID())
        let sourceResult = OperationSourceBinding(sessionID: source.sessionID, revisionID: .init(rawValue: UUID()))
        let destinationResult = OperationSourceBinding(sessionID: destination.sessionID, revisionID: .init(rawValue: UUID()))
        let a = String(repeating: "a", count: 64)
        let b = String(repeating: "b", count: 64)
        let transaction = MultiDocumentRevisionTransaction(transactionID: UUID(), outcome: .committed,
            committedSessionIDs: [source.sessionID, destination.sessionID],
            movedOccurrences: [.init(source: source, sourcePageID: Self.page, selectionIndex: 0,
                                     destinationSessionID: destination.sessionID, destinationPageID: inserted)],
            documents: [
                Self.moveChange(source, result: sourceResult, resource: 1, before: [Self.page, retained],
                                after: [retained], affected: Self.page),
                Self.moveChange(destination, result: destinationResult, resource: 2, before: [adjacent],
                                after: [adjacent, inserted], affected: inserted)
            ], failureCode: nil)
        let evidence = BatchMoveEvidence(transaction: transaction,
            source: .init(binding: sourceResult, contentHash: a, selectedName: job.inputs[0].outputName),
            destination: .init(binding: destinationResult, contentHash: b, selectedName: "moved-b.pdf"))

        func receipt(_ revision: OperationSourceBinding?, _ hash: String, _ name: String, _ resource: UInt8) throws -> BatchOutputReceipt {
            try BatchOutputReceipt(receiptID: UUID(), jobID: job.jobID, inputIDs: [job.inputs[0].inputID],
                name: name, identity: .init(resourceIdentifier: Data([resource]), contentHash: hash),
                byteCount: 100, resultRevision: revision)
        }

        let first = try receipt(sourceResult, a, evidence.source.selectedName, 3)
        let second = try receipt(destinationResult, b, evidence.destination.selectedName, 4)
        func ledger(_ outcome: FileResult.Outcome, evidence: BatchMoveEvidence?) throws -> BatchLedger {
            try BatchLedger(job: job, results: [.init(jobID: job.jobID, inputID: job.inputs[0].inputID,
                                                    outcome: outcome, moveEvidence: evidence)])
        }

        func ledger(_ outcome: FileResult.Outcome) throws -> BatchLedger {
            try ledger(outcome, evidence: evidence)
        }

        #expect(try ledger(.completed(.published([first, second]))).aggregate == .success)
        let partial = try ledger(.failed(.nameCollision, committed: [first]))
        #expect(partial.aggregate == .partial)
        #expect(partial.committedOutputs == [first])
        #expect(partial.results[0].moveEvidence == evidence)
        let cancelled = try ledger(.cancelled(committed: [second]))
        #expect(cancelled.aggregate == .cancelled)
        #expect(cancelled.committedOutputs == [second])
        #expect(try ledger(.cancelled(committed: []), evidence: nil).aggregate == .cancelled)

        let invalid = OperationError(code: .verificationFailed)
        let duplicateSide = try receipt(sourceResult, a, first.name, 5)
        let wrongHash = try receipt(destinationResult, a, second.name, 5)
        let wrongRevision = try receipt(destination, b, second.name, 5)
        let wrongName = try receipt(destinationResult, b, first.name, 5)
        let unbound = try receipt(nil, b, second.name, 5)
        for bad in [duplicateSide, wrongHash, wrongRevision, wrongName, unbound] {
            #expect(throws: invalid) { try ledger(.completed(.published([first, bad]))) }
        }
        #expect(throws: invalid) { try ledger(.completed(.published([first]))) }
        #expect(throws: invalid) { try ledger(.completed(.published([first, second])), evidence: nil) }
        #expect(throws: invalid) { try ledger(.failed(.nameCollision, committed: [first]), evidence: nil) }
        #expect(throws: invalid) { try ledger(.cancelled(committed: [wrongRevision])) }
        let wrongPair = BatchMoveEvidence(transaction: transaction, source: evidence.source,
            destination: .init(binding: destination, contentHash: b, selectedName: second.name))
        #expect(throws: invalid) { try ledger(.failed(.nameCollision, committed: [first]), evidence: wrongPair) }
    }

    @Test func latePrintTerminalKeepsAcceptanceOnTheSameInput() throws {
        let settings = try Self.printSettings()
        let base = try Self.inputs()[0]
        let input = try JobInput(inputID: base.inputID, sequence: base.sequence, source: base.source,
                                outputName: base.outputName, selection: .pages([Self.page]))
        let job = try Self.job(operation: .print(settings), inputs: [input])
        let selection = try PrintSelection(source: input.source, pageIDs: [Self.page])
        let accepted = BatchPrintAcceptance(submissionID: UUID(), jobID: job.jobID, inputID: input.inputID,
                                           selection: selection, settings: settings)
        let cancelled = try BatchLedger(job: job, results: Self.rows(job, [.cancelled(committed: [], printAcceptance: accepted)]))
        #expect(cancelled.aggregate == .cancelled)
        #expect(cancelled.results[0].printAcceptance?.submissionID == accepted.submissionID)
        #expect(cancelled.committedOutputs.isEmpty)
        let failed = try BatchLedger(job: job, results: Self.rows(job,
            [.failed(.recoveryRequired, committed: [], printAcceptance: accepted)]))
        #expect(failed.aggregate == .partial)
        #expect(failed.results[0].printAcceptance == accepted)

        let otherSelection = try PrintSelection(source: input.source, pageIDs: [PageID(rawValue: UUID())])
        let wrong = BatchPrintAcceptance(submissionID: accepted.submissionID, jobID: job.jobID, inputID: input.inputID,
                                         selection: otherSelection, settings: settings)
        #expect(throws: OperationError(code: .verificationFailed)) {
            try BatchLedger(job: job, results: Self.rows(job, [.cancelled(committed: [], printAcceptance: wrong)]))
        }
        let receipt = try Self.receipt(job, at: 0)
        #expect(throws: OperationError(code: .verificationFailed)) {
            try BatchLedger(job: job, results: Self.rows(job, [.cancelled(committed: [receipt], printAcceptance: accepted)]))
        }
    }

    @Test func interruptedSingleCopyRowsAcceptOnlyOneMatchingReceipt() throws {
        let inputs = try Array(Self.inputs().prefix(1))
        let operations: [BatchOperation] = [.compress(.lossless), .convert(format: .txt, pageIDs: [Self.page])]
        for operation in operations {
            let job = try Self.job(operation: operation, inputs: inputs)
            let first = try Self.receipt(job, at: 0)
            let extra = try BatchOutputReceipt(receiptID: UUID(), jobID: job.jobID, inputIDs: first.inputIDs,
                name: first.name, identity: .init(resourceIdentifier: Data([2]), contentHash: first.identity.contentHash),
                byteCount: first.byteCount)
            let wrongName = try BatchOutputReceipt(receiptID: UUID(), jobID: job.jobID, inputIDs: first.inputIDs,
                name: "different.pdf", identity: extra.identity, byteCount: first.byteCount)
            for receipts in [[], [first], [first, extra], [wrongName]] {
                let outcomes: [FileResult.Outcome] = [.failed(.recoveryRequired, committed: receipts),
                                                      .cancelled(committed: receipts)]
                for outcome in outcomes {
                    if receipts.isEmpty || receipts == [first] {
                        let ledger = try BatchLedger(job: job, results: Self.rows(job, [outcome]))
                        #expect(ledger.committedOutputs == receipts)
                    } else {
                        #expect(throws: OperationError(code: .verificationFailed)) {
                            try BatchLedger(job: job, results: Self.rows(job, [outcome]))
                        }
                    }
                }
            }
        }
    }

    @Test func interruptedConversionReceiptsFollowTheSelectedInputOutputPlan() throws {
        let inputs = try Self.inputs()
        let base = inputs[0]
        let first = try JobInput(inputID: base.inputID, sequence: base.sequence, source: base.source,
            outputName: "pages.png", selection: .pages([Self.page, PageID(rawValue: UUID())]))
        let other = inputs[1]
        let second = try JobInput(inputID: other.inputID, sequence: other.sequence, source: other.source,
            outputName: "other.png", selection: .pages([PageID(rawValue: UUID())]))
        let job = try Self.job(operation: .convert(format: .png), inputs: [first, second])

        func receipt(_ name: String, resource: UInt8) throws -> BatchOutputReceipt {
            try BatchOutputReceipt(receiptID: UUID(), jobID: job.jobID, inputIDs: [first.inputID], name: name,
                identity: .init(resourceIdentifier: Data([resource]), contentHash: String(repeating: "d", count: 64)),
                byteCount: 100)
        }

        let published = try receipt("pages-1.png", resource: 3)
        let outOfOrder = try receipt("pages-2.png", resource: 4)
        let correctSecond = try Self.receipt(job, at: 1)
        let interrupted = try BatchLedger(job: job, results: Self.rows(job,
            [.failed(.nameCollision, committed: [published]), .completed(.published([correctSecond]))]))
        #expect(interrupted.aggregate == .partial)
        #expect(interrupted.committedOutputs == [published, correctSecond])

        let invalid = OperationError(code: .verificationFailed)
        #expect(throws: invalid) {
            try BatchLedger(job: job, results: Self.rows(job,
                [.failed(.nameCollision, committed: [outOfOrder]), .completed(.published([correctSecond]))]))
        }
        #expect(throws: invalid) {
            try BatchLedger(job: job, results: Self.rows(job,
                [.completed(.published([published])), .completed(.published([correctSecond]))]))
        }
    }

    private static func moveChange(_ base: OperationSourceBinding, result: OperationSourceBinding, resource: UInt8,
                                   before: [PageID], after: [PageID], affected: PageID) -> MultiDocumentRevisionChange {
        let delta = EditDelta(schemaVersion: EditDelta.currentSchemaVersion, baseRevisionID: base.revisionID,
            newRevisionID: result.revisionID, affectedPageIDs: [affected], affectedResourceIDs: [],
            undoRevisionID: base.revisionID, preservationReport: .init(preserved: [], lost: []), warnings: [])
        return MultiDocumentRevisionChange(sessionID: base.sessionID,
            sourceIdentity: .init(resourceIdentifier: Data([resource]), contentHash: String(repeating: "c", count: 64)),
            baseRevisionID: base.revisionID, newRevisionID: result.revisionID, undoRevisionID: base.revisionID,
            delta: delta, beforePageIDs: before, afterPageIDs: after)
    }

    private static let page = PageID(rawValue: T082RequestWire.id(801))

    private static func printSettings() throws -> PrintSettings {
        try PrintSettings(copies: 2, paper: .a4, orientation: .landscape, pagesPerSheet: .two)
    }

    private static func inputs() throws -> [JobInput] {
        try T082MixedBatch.inputs.map {
            try JobInput(inputID: $0.id, sequence: $0.sequence, source: $0.source, outputName: $0.outputName)
        }
    }

    private static func request(_ command: DocumentCommand, primary: OperationSourceBinding,
                                additional: [OperationSourceBinding] = []) -> OperationRequest {
        OperationRequest(operationID: UUID(), sessionID: primary.sessionID, expectedRevisionID: primary.revisionID,
                         command: command, idempotencyKey: UUID(), additionalSources: additional)
    }

    private static func job(operation: BatchOperation, inputs: [JobInput]) throws -> BatchJob {
        let intent = try BatchRequest(inputs: inputs, operation: operation)
        let primary = try #require(intent.sourceBindings.first)
        return try BatchJob(request: request(.batch(intent), primary: primary, additional: Array(intent.sourceBindings.dropFirst())),
                            createdAt: Date(timeIntervalSinceReferenceDate: 1))
    }

    private static func rows(_ job: BatchJob, _ outcomes: [FileResult.Outcome]) -> [FileResult] {
        zip(job.inputs, outcomes).map { FileResult(jobID: job.jobID, inputID: $0.inputID, outcome: $1) }
    }

    private static func receipt(_ job: BatchJob, at index: Int, inputIDs: [UUID]? = nil,
                                receiptID: UUID = UUID()) throws -> BatchOutputReceipt {
        let input = job.inputs[index]
        return try BatchOutputReceipt(receiptID: receiptID, jobID: job.jobID, inputIDs: inputIDs ?? [input.inputID],
            name: input.outputName,
            identity: .init(resourceIdentifier: Data([UInt8(index + 1)]), contentHash: String(repeating: "a", count: 64)),
            byteCount: 100 + Int64(index))
    }

    private static func roundTrip(_ request: OperationRequest) throws {
        try request.validate()
        let decoded = try OperationRequest.decodeStrict(from: JSONEncoder().encode(request))
        #expect(decoded == request)
    }
}

extension BatchValuesTests {
    @MainActor @Test func productionReaderDispatcherRefusesEveryGenericAction() async throws {
        let temp = try physicalTestTemporaryDirectory()
        let root = temp.appendingPathComponent("T083-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceURL = root.appendingPathComponent("source.pdf")
        let secondURL = root.appendingPathComponent("second.pdf")
        let workspace = root.appendingPathComponent("private")
        let outputURL = root.appendingPathComponent("new.pdf")
        let sourceBytes = T048SyntheticPDF.pdf(T048SyntheticPDF.a)
        let secondBytes = T048SyntheticPDF.pdf(T048SyntheticPDF.b)
        try sourceBytes.write(to: sourceURL, options: .withoutOverwriting)
        try secondBytes.write(to: secondURL, options: .withoutOverwriting)
        let source = FileAccessSelection(id: UUID(), selectedURL: sourceURL, role: .sourceRead)
        let secondSource = FileAccessSelection(id: UUID(), selectedURL: secondURL, role: .sourceRead)
        let output = FileAccessSelection(id: UUID(), selectedURL: outputURL, role: .outputWrite)
        let reader = try ReaderDocumentService(store: SessionStore(rootURL: workspace), workspaceURL: workspace,
                                               client: DocumentWorkerClient())
        do {
            let opened = try await reader.open(source)
            let second = try await reader.open(secondSource)
            let revision = try #require(opened.currentRevisionID)
            let secondRevision = try #require(second.currentRevisionID)
            let current = try #require(opened.revisions.first { $0.revisionID == revision })
            let page = try #require(opened.pageIDs.first)
            let binding = OperationSourceBinding(sessionID: opened.sessionID, revisionID: revision)
            let secondBinding = OperationSourceBinding(sessionID: second.sessionID, revisionID: secondRevision)
            let selection = try PrintSelection(source: binding, pageIDs: [page])
            let jobInput = try JobInput(inputID: UUID(), sequence: 1, source: binding, outputName: "new.pdf")
            let legacyRead = reader.localRequest(opened.sessionID, revision, UUID())
            let settings = try Self.printSettings()
            let requests = try [
                Self.request(.batch(BatchRequest(inputs: [jobInput], operation: .compress(.lossless))), primary: binding),
                Self.request(.compress(.init(revisionID: revision, settings: .lossless)), primary: binding),
                Self.request(.print(PrintRequest(selections: [selection], settings: settings)), primary: binding)
            ]
            let png = PNGConversionSettings(dpi: 72, colorProfile: "sRGB", alpha: false, background: "white")
            let review = ReviewCommand.setVisibility(annotationIDs: [UUID()], visible: false)
            let move = MultiDocumentMoveRequest(operationID: UUID(),
                source: PageSelection(source: binding, range: .init(pageIDs: [page])),
                destination: secondBinding, at: 1, sourceOutput: output, destinationOutput: nil)
            // Each caller-constructible Input case has a representative. The
            // three dedicated security inputs require fileprivate initializers.
            let inputs: [(String, ReaderDocumentService.Input)] = [
                ("open", .open(source, nil)), ("query", .query), ("bookmarks", .bookmarks),
                ("bookmark", .bookmark), ("save", .save(output)), ("undo", .history(false)),
                ("redo", .history(true)), ("close", .close), ("presentation", .presentation(false)),
                ("presentation with bytes", .presentation(true)),
                ("render", .render(.init(pageID: page, pixelWidth: 32, pixelHeight: 32))),
                ("editor", .editor(.metadata)), ("review", .review(review, [])),
                ("review read", .reviewRead(.listComments(filter: .init(query: nil, author: nil, includeHidden: false),
                                                          sort: .pageThenPositionThenID), nil)),
                ("forms", .forms(.inventory)), ("move", .move(move)),
                ("pages", .pages(output)), ("comparison", .comparison),
                ("export", .t101Export(.init(operation: legacyRead, pages: [0], options: .png(png), destination: output))),
                ("OCR capabilities", .t101Capabilities),
                ("OCR", .t101OCR(.init(operation: legacyRead, pages: [0], mode: .searchable, language: "en-US",
                                       visionRevision: 1)))
            ]
            let before = try Self.inventory(workspace)
            let refusal = OperationError(code: .unsupportedContent)
            let scheduler = try OperationScheduler<UUID> { _, _ in
                Issue.record("T083 intent reached scheduler execution")
                throw OperationError(code: .verificationFailed)
            }
            for request in requests {
                try Self.roundTrip(request)
                let descriptor = WorkerSourceDescriptor(operationID: request.operationID, sessionID: opened.sessionID,
                    revision: .init(revisionID: revision, contentHash: current.contentHash),
                    identity: try #require(opened.sourceIdentity), byteCount: current.byteCount)
                let transport = WorkerTransportRequest(schemaVersion: 1, operation: request, sources: [descriptor],
                    stage: .init(stageID: UUID(), resourceIdentifier: Data(repeating: 1, count: 16), byteLimit: 1024))
                let transportBytes = try JSONEncoder().encode(transport)
                #expect(throws: refusal) { try WorkerTransportCodec.validate(transport) }
                #expect(throws: refusal) { try WorkerTransportCodec.decodeRequest(transportBytes) }
                let stage = FoundationStageRequest(transport: transport, manifest: current.pageManifest, phase: .roundTrip)
                #expect(throws: refusal) { try stage.validate() }
                let inspection = PermissionInspection(source: descriptor, permissions: opened.permissionSnapshot,
                                                      certificateSignatures: .absent)
                #expect(throws: refusal) {
                    try PermissionAuthorizer.authorize(.print, request: request, source: descriptor, inspection: inspection)
                }
                await #expect(throws: refusal) { try await scheduler.submit(request) }
                #expect(await scheduler.snapshot(for: request.operationID) == nil)

                for (name, input) in inputs {
                    await #expect(throws: refusal, "Production dispatcher must refuse \(name)") {
                        _ = try await reader.perform(request, input: input)
                    }
                }
                await #expect(throws: refusal) { _ = try await reader.query(request) }
                await #expect(throws: refusal) { _ = try await reader.bookmark(request) }
                #expect(try await reader.snapshot(session: opened.sessionID) == opened)
                #expect(try await reader.snapshot(session: second.sessionID) == second)
                #expect(try Self.inventory(workspace) == before)
                #expect(try Data(contentsOf: sourceURL) == sourceBytes)
                #expect(try Data(contentsOf: secondURL) == secondBytes)
                #expect(!FileManager.default.fileExists(atPath: outputURL.path))
                #expect(reader.publicationRequiringInspection == nil)
            }
        } catch {
            let _: Void? = try? await reader.finish()
            throw error
        }
        try await reader.finish()
    }

    private static func inventory(_ root: URL) throws -> [String: Data] {
        let entries = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]))
        var files: [String: Data] = [:]
        for case let url as URL in entries where try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
            files[url.path] = try Data(contentsOf: url)
        }
        return files
    }
}
