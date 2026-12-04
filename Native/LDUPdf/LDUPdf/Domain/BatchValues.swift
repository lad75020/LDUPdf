import Foundation

// T083 values carry intent and correlation only. They confer no access,
// execution permission, publication authority, or system print approval.
nonisolated enum CompressionSettings: Codable, Sendable, Equatable {
    case lossless
    case lossy(LossyCompressionSettings)
}

nonisolated struct LossyCompressionSettings: Codable, Sendable, Equatable {
    let imageQuality: Double
    let maximumImageDPI: Int

    init(imageQuality: Double, maximumImageDPI: Int) throws(OperationError) {
        guard imageQuality.isFinite, (0...1).contains(imageQuality),
              (36...2400).contains(maximumImageDPI) else {
            throw OperationError(code: .unsupportedContent)
        }
        self.imageQuality = imageQuality
        self.maximumImageDPI = maximumImageDPI
    }
}

nonisolated struct CompressionRequest: Codable, Sendable, Equatable {
    let revisionID: RevisionID
    let settings: CompressionSettings
}

nonisolated struct PrintSettings: Codable, Sendable, Equatable {
    enum Orientation: String, Codable, Sendable { case portrait, landscape }
    enum Paper: String, Codable, Sendable {
        case a4 = "iso-a4", a3 = "iso-a3", letter = "na-letter", legal = "na-legal"
    }
    enum PagesPerSheet: Int, Codable, Sendable {
        case one = 1, two = 2, four = 4, six = 6, nine = 9, sixteen = 16
    }

    let copies: Int
    let paper: Paper
    let orientation: Orientation
    let pagesPerSheet: PagesPerSheet

    init(copies: Int, paper: Paper, orientation: Orientation, pagesPerSheet: PagesPerSheet) throws(OperationError) {
        guard (1...999).contains(copies) else { throw OperationError(code: .unsupportedContent) }
        self.copies = copies
        self.paper = paper
        self.orientation = orientation
        self.pagesPerSheet = pagesPerSheet
    }
}

nonisolated struct PrintSelection: Codable, Sendable, Equatable {
    let source: OperationSourceBinding
    let pageIDs: [PageID]

    init(source: OperationSourceBinding, pageIDs: [PageID]) throws(OperationError) {
        try BatchValueAdmission.pages(pageIDs)
        self.source = source
        self.pageIDs = pageIDs
    }
}

nonisolated struct PrintRequest: Codable, Sendable, Equatable {
    let selections: [PrintSelection]
    let settings: PrintSettings

    init(selections: [PrintSelection], settings: PrintSettings) throws(OperationError) {
        try BatchValueAdmission.sources(selections.map(\.source))
        self.selections = selections
        self.settings = settings
    }
}

nonisolated enum BatchPageSelection: Sendable, Equatable {
    case pages([PageID])
    case ranges([[PageID]])

    func validate() throws(OperationError) {
        switch self {
        case .pages(let ids):
            try BatchValueAdmission.pages(ids)
        case .ranges(let ranges):
            guard !ranges.isEmpty, ranges.count <= PageOperationLimits.maximumPages else {
                throw OperationError(code: .unsupportedContent)
            }
            var remaining = PageOperationLimits.maximumPages
            var selected = Set<PageID>()
            for range in ranges {
                try BatchValueAdmission.pages(range)
                guard range.count <= remaining else { throw OperationError(code: .resourceLimit) }
                remaining -= range.count
                for id in range where !selected.insert(id).inserted {
                    throw OperationError(code: .unsupportedContent)
                }
            }
        }
    }
}

nonisolated struct JobInput: Sendable, Equatable {
    let inputID: UUID
    /// One-based position in the user's immutable selection.
    let sequence: Int
    let source: OperationSourceBinding
    /// Ordered pages or ranges in the exact source revision above.
    let selection: BatchPageSelection?
    /// A proposed leaf name. Repeated proposals are allowed for collision reporting.
    let outputName: String

    init(inputID: UUID, sequence: Int, source: OperationSourceBinding, outputName: String,
         selection: BatchPageSelection? = nil) throws(OperationError) {
        guard (1...BatchValueAdmission.maximumInputs).contains(sequence) else {
            throw OperationError(code: .unsupportedContent)
        }
        try BatchValueAdmission.outputName(outputName)
        try selection?.validate()
        self.inputID = inputID
        self.sequence = sequence
        self.source = source
        self.outputName = outputName
        self.selection = selection
    }
}

nonisolated enum BatchOperation: Codable, Sendable, Equatable {
    enum CreateMode: String, Codable, Sendable { case singlePDF }
    enum RemovableElement: String, Codable, Sendable {
        case annotation, attachment, link
    }

    case convert(format: ConversionFormat, pageIDs: [PageID]? = nil)
    case merge
    case split(ranges: [[PageID]]? = nil)
    case insert(pageIDs: [PageID]? = nil, destination: OperationSourceBinding, at: Int)
    case move(pageIDs: [PageID]? = nil, destination: OperationSourceBinding, at: Int)
    case create(outputMode: CreateMode)
    case ocr(mode: OCRMode, languages: [String], pageIDs: [PageID]? = nil)
    case compress(CompressionSettings)
    case print(PrintSettings)
    case encrypt(requireOpeningPassword: Bool, canPrint: Bool)
    case decrypt
    case addWatermark(text: String)
    case removeWatermark(elementID: UUID)
    case addBackground(sRGB: [Double])
    case removeBackground(elementID: UUID)
    case addHeader(text: String)
    case removeHeader(elementID: UUID)
    case addFooter(text: String)
    case removeFooter(elementID: UUID)
    case addBates(prefix: String, start: Int, digits: Int)
    case removeBates(elementID: UUID)
    case removeSupportedElement(kind: RemovableElement, elementID: UUID)

    var destination: OperationSourceBinding? {
        switch self {
        case .insert(_, let destination, _), .move(_, let destination, _): destination
        default: nil
        }
    }

    // The command-level spelling is the legacy single-input wire form.
    var legacySelection: BatchPageSelection? {
        switch self {
        case .convert(_, let pages), .insert(let pages, _, _), .move(let pages, _, _), .ocr(_, _, let pages):
            pages.map(BatchPageSelection.pages)
        case .split(let ranges): ranges.map(BatchPageSelection.ranges)
        default: nil
        }
    }

    func validate() throws(OperationError) {
        try legacySelection?.validate()
        switch self {
        case .convert(let format, _):
            guard ConversionRegistry.exports.contains(format) else { throw OperationError(code: .unsupportedFormat) }
        case .insert(_, _, let at), .move(_, _, let at):
            guard (0...PageOperationLimits.maximumPages).contains(at) else {
                throw OperationError(code: .unsupportedContent)
            }
        case .ocr(_, let languages, _):
            guard (1...32).contains(languages.count), Set(languages).count == languages.count,
                  languages.allSatisfy({ !$0.hasPrefix("zz") && $0.utf8.count <= 12 &&
                      $0.range(of: #"^[a-z]{2,3}(-[A-Z][a-z]{3})?(-[A-Z]{2})?$"#,
                               options: .regularExpression) != nil }) else {
                throw OperationError(code: .languageUnsupported)
            }
        case .addWatermark(let text), .addHeader(let text), .addFooter(let text):
            try BatchValueAdmission.text(text, limit: 4096)
        case .addBackground(let channels):
            guard channels.count == 3, channels.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else {
                throw OperationError(code: .unsupportedContent)
            }
        case .addBates(let prefix, let start, let digits):
            try BatchValueAdmission.text(prefix, limit: 128, allowsEmpty: true)
            guard (1...12).contains(digits), start >= 0, String(start).count <= digits else {
                throw OperationError(code: .unsupportedContent)
            }
        case .merge, .split, .create, .compress, .print, .encrypt, .decrypt, .removeWatermark, .removeBackground,
             .removeHeader, .removeFooter, .removeBates, .removeSupportedElement:
            break
        }
    }
}

/// Session-local intent for a row that can produce one fresh copy.
nonisolated struct BatchContinuationIntent: Sendable {
    enum Action: Sendable {
        case split([PageID], legacy: Bool)
        case losslessCompression
    }

    let source: OperationSourceBinding
    let action: Action
}

nonisolated struct BatchRequest: Codable, Sendable, Equatable {
    let inputs: [JobInput]
    let operation: BatchOperation

    init(inputs: [JobInput], operation: BatchOperation) throws(OperationError) {
        try operation.validate()
        guard inputs.enumerated().allSatisfy({ $0.element.sequence == $0.offset + 1 }),
              Set(inputs.map(\.inputID)).count == inputs.count else {
            throw OperationError(code: .revisionConflict)
        }
        let sources = inputs.map(\.source)
        try BatchValueAdmission.sources(sources)
        if operation.legacySelection != nil {
            guard inputs.count == 1, inputs.first?.selection == nil else {
                throw OperationError(code: .unsupportedContent)
            }
        }
        for input in inputs {
            switch (operation, input.selection ?? operation.legacySelection) {
            case (.convert, .pages), (.insert, .pages), (.move, .pages), (.ocr, .pages),
                 (.split, .ranges), (.print, .pages), (.print, nil):
                break
            case (.convert, _), (.insert, _), (.move, _), (.ocr, _), (.split, _), (.print, _),
                 (_, .some):
                throw OperationError(code: .unsupportedContent)
            default:
                break
            }
        }
        if let destination = operation.destination {
            guard !sources.contains(where: { $0.sessionID == destination.sessionID }) else {
                throw OperationError(code: .revisionConflict)
            }
        }
        if case .merge = operation {
            guard inputs.count >= 2, Set(inputs.map(\.outputName)).count == 1 else {
                throw OperationError(code: .unsupportedContent)
            }
        }
        self.inputs = inputs
        self.operation = operation
    }

    /// Effective selection for an input of this request, including the T082 spelling.
    func selection(for inputID: UUID) -> BatchPageSelection? {
        guard let input = inputs.first(where: { $0.inputID == inputID }) else { return nil }
        return input.selection ?? operation.legacySelection
    }

    /// Primary, then selected inputs in order, then the separate insertion/move target.
    var sourceBindings: [OperationSourceBinding] {
        inputs.map(\.source) + (operation.destination.map { [$0] } ?? [])
    }
}

nonisolated enum BatchValueAdmission {
    static let maximumInputs = 128

    static func sources(_ sources: [OperationSourceBinding]) throws(OperationError) {
        guard !sources.isEmpty else { throw OperationError(code: .unsupportedContent) }
        guard sources.count <= maximumInputs else { throw OperationError(code: .resourceLimit) }
        guard Set(sources.map(\.sessionID)).count == sources.count else {
            throw OperationError(code: .revisionConflict)
        }
    }

    static func pages(_ ids: [PageID]) throws(OperationError) {
        try OrderedPageRange(pageIDs: ids).validatePayload()
        guard Set(ids).count == ids.count else { throw OperationError(code: .unsupportedContent) }
    }

    static func outputName(_ name: String) throws(OperationError) {
        try text(name, limit: 255)
        guard name != ".", name != "..", !name.contains("/"), !name.contains("\\"), !name.contains(":") else {
            throw OperationError(code: .unsupportedContent)
        }
    }

    static func text(_ value: String, limit: Int, allowsEmpty: Bool = false) throws(OperationError) {
        guard value.utf8.count <= limit,
              (allowsEmpty && value.isEmpty) || !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw OperationError(code: .unsupportedContent)
        }
    }
}

// Session-only values. Receipts must be formed by the host from observed
// publication or native acceptance. None can be decoded from worker/user JSON.
nonisolated struct BatchJob: Sendable, Equatable {
    let request: OperationRequest
    let createdAt: Date
    let intent: BatchRequest

    var jobID: UUID { request.operationID }
    var inputs: [JobInput] { intent.inputs }

    init(request: OperationRequest, createdAt: Date) throws(OperationError) {
        try request.validate()
        try FoundationValueAdmission.date(createdAt)
        guard case .batch(let intent) = request.command else { throw OperationError(code: .unsupportedContent) }
        self.request = request
        self.createdAt = createdAt
        self.intent = intent
    }
}

nonisolated struct BatchOutputReceipt: Sendable, Equatable {
    let receiptID: UUID
    let jobID: UUID
    let inputIDs: [UUID]
    let name: String
    let identity: SourceIdentity
    let byteCount: Int64
    /// For a move, the exact private revision from which this copy was published.
    let resultRevision: OperationSourceBinding?

    init(receiptID: UUID, jobID: UUID, inputIDs: [UUID], name: String,
         identity: SourceIdentity, byteCount: Int64, resultRevision: OperationSourceBinding? = nil) throws(OperationError) {
        try BatchValueAdmission.outputName(name)
        try identity.validate()
        guard (1...BatchValueAdmission.maximumInputs).contains(inputIDs.count),
              Set(inputIDs).count == inputIDs.count, byteCount > 0 else {
            throw OperationError(code: .verificationFailed)
        }
        self.receiptID = receiptID
        self.jobID = jobID
        self.inputIDs = inputIDs
        self.name = name
        self.identity = identity
        self.byteCount = byteCount
        self.resultRevision = resultRevision
    }
}

/// Host observations from one private paired commit, with each intended Save As name.
nonisolated struct BatchMoveEvidence: Sendable, Equatable {
    struct ResultRevision: Sendable, Equatable {
        let binding: OperationSourceBinding
        let contentHash: String
        let selectedName: String
    }

    let transaction: MultiDocumentRevisionTransaction
    let source: ResultRevision
    let destination: ResultRevision

    func validate(input: JobInput, destination base: OperationSourceBinding, at: Int, pages: [PageID],
                  outputs: [BatchOutputReceipt], completed: Bool) throws(OperationError) {
        try transaction.validate()
        let revisions = [source, destination]
        let bases = [input.source, base]
        let moves = transaction.movedOccurrences
        guard transaction.outcome == .committed, transaction.documents.count == 2,
              source.selectedName == input.outputName,
              moves.map(\.sourcePageID) == pages,
              moves.allSatisfy({ $0.source == input.source && $0.destinationSessionID == base.sessionID }) else {
            throw OperationError(code: .verificationFailed)
        }
        for index in bases.indices {
            let before = bases[index]
            let document = transaction.documents[index]
            let result = revisions[index]
            try FoundationValueAdmission.hash(result.contentHash)
            try BatchValueAdmission.outputName(result.selectedName)
            guard document.sessionID == before.sessionID, document.baseRevisionID == before.revisionID,
                  result.binding.sessionID == before.sessionID, result.binding.revisionID == document.newRevisionID else {
                throw OperationError(code: .verificationFailed)
            }
        }
        let resultPages = transaction.documents[1].afterPageIDs
        guard Array(resultPages.dropFirst(at).prefix(pages.count)) == moves.map(\.destinationPageID),
              outputs.count <= 2, !completed || outputs.count == 2 else {
            throw OperationError(code: .verificationFailed)
        }
        var seen = Set<SessionID>()
        for output in outputs {
            guard let binding = output.resultRevision,
                  let revision = revisions.first(where: { $0.binding == binding }),
                  seen.insert(binding.sessionID).inserted,
                  output.identity.contentHash == revision.contentHash, output.name == revision.selectedName else {
                throw OperationError(code: .verificationFailed)
            }
        }
    }
}

/// A native acceptance observation correlated to the submitted source range.
/// It records no printer identifier or physical delivery claim.
nonisolated struct BatchPrintAcceptance: Sendable, Equatable {
    let submissionID: UUID
    let jobID: UUID
    let inputID: UUID
    let selection: PrintSelection
    let settings: PrintSettings
}

nonisolated struct FileResult: Sendable, Equatable {
    nonisolated struct HTMLFolderResidue: Sendable, Equatable {
        enum Disposition: Sendable, Equatable {
            case confirmedInstalled, possiblyRetained
        }

        let name: String
        let disposition: Disposition
    }

    enum Completion: Sendable, Equatable {
        case published([BatchOutputReceipt])
        case printAccepted(BatchPrintAcceptance)
    }

    enum SkipDisposition: Sendable, Equatable { case evaluated, notStarted }

    enum Outcome: Sendable, Equatable {
        case completed(Completion)
        case failed(OperationErrorCode, committed: [BatchOutputReceipt], printAcceptance: BatchPrintAcceptance? = nil)
        case skipped(OperationErrorCode, disposition: SkipDisposition)
        case cancelled(committed: [BatchOutputReceipt], printAcceptance: BatchPrintAcceptance? = nil)
    }

    let jobID: UUID
    let inputID: UUID
    let outcome: Outcome
    let warnings: [OperationErrorCode]
    let moveEvidence: BatchMoveEvidence?
    let htmlFolderResidue: HTMLFolderResidue?

    init(jobID: UUID, inputID: UUID, outcome: Outcome, warnings: [OperationErrorCode] = [],
         moveEvidence: BatchMoveEvidence? = nil, htmlFolderResidue: HTMLFolderResidue? = nil) {
        self.jobID = jobID
        self.inputID = inputID
        self.outcome = outcome
        self.warnings = warnings
        self.moveEvidence = moveEvidence
        self.htmlFolderResidue = htmlFolderResidue
    }

    var committedOutputs: [BatchOutputReceipt] {
        switch outcome {
        case .completed(.published(let receipts)), .failed(_, let receipts, _), .cancelled(let receipts, _): receipts
        case .completed(.printAccepted), .skipped: []
        }
    }

    var printAcceptance: BatchPrintAcceptance? {
        switch outcome {
        case .completed(.printAccepted(let acceptance)): acceptance
        case .failed(_, _, let acceptance), .cancelled(_, let acceptance): acceptance
        case .completed(.published), .skipped: nil
        }
    }
}

nonisolated struct BatchLedger: Sendable, Equatable {
    enum Aggregate: Sendable, Equatable { case success, partial, failure, cancelled }

    let job: BatchJob
    let results: [FileResult]
    let aggregate: Aggregate
    /// Unique published copies in first-observed order.
    let committedOutputs: [BatchOutputReceipt]

    init(job: BatchJob, results: [FileResult]) throws(OperationError) {
        guard results.map(\.inputID) == job.inputs.map(\.inputID),
              results.allSatisfy({ $0.jobID == job.jobID }) else {
            throw OperationError(code: .revisionConflict)
        }
        var outputs: [BatchOutputReceipt] = []
        switch job.intent.operation {
        case .merge:
            outputs = try Self.mergeOutputs(job, results: results)
        default:
            var receiptIDs = Set<UUID>()
            var resources = Set<Data>()
            var printIDs = Set<UUID>()
            var expectedTarget = job.intent.operation.destination
            for (input, result) in zip(job.inputs, results) {
                try Self.validateEvidence(result, input: input, intent: job.intent,
                                          expectedTarget: expectedTarget, printIDs: &printIDs)
                if case .completed = result.outcome, let move = result.moveEvidence {
                    expectedTarget = move.destination.binding
                }
                for receipt in result.committedOutputs {
                    guard receipt.jobID == job.jobID, receipt.inputIDs == [input.inputID],
                          receiptIDs.insert(receipt.receiptID).inserted,
                          resources.insert(receipt.identity.resourceIdentifier).inserted else {
                        throw OperationError(code: .verificationFailed)
                    }
                    outputs.append(receipt)
                }
            }
        }
        aggregate = try Self.summarize(results, hasCommittedWork: !outputs.isEmpty || results.contains {
            $0.printAcceptance != nil || $0.moveEvidence != nil
        }, isMerge: job.intent.operation == .merge,
           requiresTargetChain: job.inputs.count > 1 && job.intent.operation.destination != nil)
        self.job = job
        self.results = results
        committedOutputs = outputs
    }

    private static func validateEvidence(_ result: FileResult, input: JobInput, intent: BatchRequest,
                                         expectedTarget: OperationSourceBinding?,
                                         printIDs: inout Set<UUID>) throws(OperationError) {
        let outputs = result.committedOutputs
        let selection = input.selection ?? intent.operation.legacySelection
        let completed: Bool
        if case .completed = result.outcome { completed = true } else { completed = false }

        if case .move(_, _, let at) = intent.operation {
            if let evidence = result.moveEvidence, case .pages(let pages) = selection {
                if case .skipped = result.outcome { throw OperationError(code: .verificationFailed) }
                guard let expectedTarget else { throw OperationError(code: .verificationFailed) }
                try evidence.validate(input: input, destination: expectedTarget, at: at, pages: pages,
                                      outputs: outputs, completed: completed)
            } else if completed || !outputs.isEmpty {
                throw OperationError(code: .verificationFailed)
            }
        } else {
            guard result.moveEvidence == nil, outputs.allSatisfy({ $0.resultRevision == nil }) else {
                throw OperationError(code: .verificationFailed)
            }
        }

        if case .print(let settings) = intent.operation {
            guard outputs.isEmpty else { throw OperationError(code: .verificationFailed) }
            if let acceptance = result.printAcceptance {
                guard acceptance.jobID == result.jobID, acceptance.inputID == input.inputID,
                      acceptance.selection.source == input.source, acceptance.settings == settings,
                      selection == nil || selection == .pages(acceptance.selection.pageIDs),
                      printIDs.insert(acceptance.submissionID).inserted else {
                    throw OperationError(code: .verificationFailed)
                }
            } else if completed {
                throw OperationError(code: .verificationFailed)
            }
            return
        }
        guard result.printAcceptance == nil else { throw OperationError(code: .verificationFailed) }
        if !completed && outputs.isEmpty { return }

        let valid: Bool
        switch (intent.operation, selection) {
        case (.move, _):
            valid = true // The paired evidence already checks each receipt.
        case (.split, .ranges(let ranges)):
            valid = (completed ? outputs.count == ranges.count : outputs.count <= ranges.count)
                && (ranges.count == 1 ? outputs.first?.name == input.outputName
                                      : Set(outputs.map(\.name)).count == outputs.count)
        case (.convert(let format, _), .pages(let pages)):
            valid = conversionOutputs(outputs.map(\.name), format: format, pages: pages.count,
                                      name: input.outputName, completed: completed)
        default:
            valid = outputs.count == 1 && outputs.first?.name == input.outputName
        }
        guard valid else { throw OperationError(code: .verificationFailed) }
    }

    private static func conversionOutputs(_ names: [String], format: ConversionFormat, pages: Int,
                                          name: String, completed: Bool) -> Bool {
        if format == .html {
            guard (completed ? names.count == pages + 1 : names.count <= pages + 1),
                  names.first == name else { return false }
            return names.dropFirst().enumerated().allSatisfy { $0.element == "page-\($0.offset + 1).png" }
        }

        let multipleCount: Int?
        let allowsSingle: Bool
        switch format {
        case .png, .jpeg, .gif:
            allowsSingle = pages == 1
            multipleCount = pages
        case .tiff:
            allowsSingle = true
            multipleCount = pages
        case .csv:
            allowsSingle = true
            // Only the exporter knows the realized table count on interruption.
            multipleCount = completed ? names.count : Int.max
        default:
            allowsSingle = true
            multipleCount = nil
        }
        if allowsSingle && names == [name] { return true }
        guard let multipleCount, multipleCount > 1,
              (completed ? names.count == multipleCount : names.count <= multipleCount) else { return false }

        let path = name as NSString
        let stem = path.deletingPathExtension
        let suffix = path.pathExtension.isEmpty ? "" : ".\(path.pathExtension)"
        return names.enumerated().allSatisfy { $0.element == "\(stem)-\($0.offset + 1)\(suffix)" }
    }

    private static func mergeOutputs(_ job: BatchJob, results: [FileResult]) throws(OperationError) -> [BatchOutputReceipt] {
        guard let first = results.first,
              results.allSatisfy({ $0.outcome == first.outcome && $0.moveEvidence == nil && $0.printAcceptance == nil }) else {
            throw OperationError(code: .verificationFailed)
        }
        let outputs = first.committedOutputs
        switch first.outcome {
        case .completed(.published):
            guard outputs.count == 1 else { throw OperationError(code: .verificationFailed) }
        case .failed, .cancelled, .skipped(_, .notStarted): break
        case .skipped(_, .evaluated), .completed(.printAccepted):
            throw OperationError(code: .verificationFailed)
        }
        if let output = outputs.first {
            guard outputs.count == 1, output.jobID == job.jobID,
                  output.inputIDs == job.inputs.map(\.inputID), output.name == job.inputs.first?.outputName,
                  output.resultRevision == nil else {
                throw OperationError(code: .verificationFailed)
            }
        }
        return outputs
    }

    private static func summarize(_ results: [FileResult], hasCommittedWork: Bool, isMerge: Bool,
                                  requiresTargetChain: Bool) throws(OperationError) -> Aggregate {
        var stop: OperationErrorCode?
        var completed = 0
        for result in results {
            if let stop, !isMerge {
                guard case .skipped(let reason, .notStarted) = result.outcome, reason == stop else {
                    throw OperationError(code: .verificationFailed)
                }
                continue
            }
            switch result.outcome {
            case .completed:
                guard !result.warnings.contains(where: { warning in
                    switch warning {
                    case .fidelityRequiresReview, .verificationFailed, .workerCrashed, .recoveryRequired, .cancelled: true
                    default: false
                    }
                }) else { throw OperationError(code: .verificationFailed) }
                completed += 1
            case .cancelled: stop = .cancelled
            case .failed(let reason, _, _):
                guard reason != .cancelled else { throw OperationError(code: .verificationFailed) }
                if reason == .workerCrashed || reason == .recoveryRequired { stop = .recoveryRequired }
                else if requiresTargetChain { stop = reason }
            case .skipped(let reason, .notStarted):
                // Cancellation may occur before the first input or between inputs.
                guard reason == .cancelled else { throw OperationError(code: .verificationFailed) }
                stop = reason
            case .skipped(let reason, .evaluated):
                guard reason != .cancelled, reason != .workerCrashed, reason != .recoveryRequired else {
                    throw OperationError(code: .verificationFailed)
                }
                if requiresTargetChain { stop = reason }
            }
        }
        if stop == .cancelled { return .cancelled }
        if completed == results.count { return .success }
        return completed > 0 || hasCommittedWork ? .partial : .failure
    }
}
