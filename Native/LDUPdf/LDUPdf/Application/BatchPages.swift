import Foundation

extension BatchCoordinator {
    func merge(_ job: BatchJob, selections: Selections) async -> Attempt {
        var attempt = Attempt()
        do {
            try Task.checkCancellation()
            guard let primary = job.inputs.first, let output = selections.mergeOutput else {
                throw OperationError(code: .permissionDenied)
            }
            _ = try destination([output], named: primary.outputName)
            try await preflight(output)
            guard job.inputs.count <= PageOperationLimits.maximumSources else {
                throw OperationError(code: .resourceLimit)
            }
            var picks: [PageSelection] = []
            for input in job.inputs {
                let session = try await source(input.source, operationID: job.jobID)
                picks.append(pageSelection(input.source, pages: session.pageIDs))
            }
            let otherSources = job.inputs.dropFirst().map(\.source)
            let request = command(.pages(command: .merge(sources: picks)), on: primary.source, additional: otherSources)
            let merged = try await reader.pages(request)
            if let failure = merged.failure { throw failure }
            guard let session = merged.session,
                  session.currentRevisionID == merged.mapping.destination.newRevisionID else {
                throw OperationError(code: .verificationFailed)
            }
            try await publishRevision(session, selected: output, job: job, inputs: job.inputs,
                                      checking: otherSources, into: &attempt)
        } catch {
            attempt.record(Self.failure(error))
        }
        if reader.cleanupUncertain || !reader.client.foundationDrained { attempt.record(.recoveryRequired) }
        return attempt
    }

    func split(_ input: JobInput, job: BatchJob, session: DocumentSession, ranges: [[PageID]],
               outputs: [FileAccessSelection], into attempt: inout Attempt) async throws {
        guard !ranges.isEmpty, ranges.count == outputs.count else { throw OperationError(code: .permissionDenied) }
        if ranges.count == 1 { _ = try destination(outputs, named: input.outputName) }
        try distinctOutputs(outputs)
        guard Set(outputs.compactMap { $0.selectedURL?.lastPathComponent }).count == outputs.count else {
            throw OperationError(code: .nameCollision)
        }
        for (range, output) in zip(ranges, outputs) {
            _ = try OrderedPageRange(pageIDs: range).validated(in: .init(pageIDs: session.pageIDs))
            do {
                try await preflight(output)
            } catch let error as OperationError where error.code == .nameCollision {
                // This boundary precedes every Split worker call and publication.
                attempt.existingDestinationBeforeDispatch = ranges.count == 1
                throw error
            }
        }
        for (range, output) in zip(ranges, outputs) {
            try Task.checkCancellation()
            let request = command(.pages(command: .split(groups: [pageSelection(input.source, pages: range)])),
                                  on: input.source)
            let result = try await reader.pages(request, output: output)
            if let receipt = result.publication {
                try append(receipt, selected: output, expectedID: request.operationID,
                                 job: job, inputs: [input], into: &attempt)
            } else if result.failure == nil {
                throw OperationError(code: .verificationFailed)
            }
            if let error = result.failure { attempt.record(error.code) }
            if attempt.failure != nil { return }
        }
    }

    func insert(_ input: JobInput, job: BatchJob, pages: [PageID], target: OperationSourceBinding,
                at: Int, output: FileAccessSelection, into attempt: inout Attempt) async throws {
        let targetSession = try await source(target, operationID: job.jobID)
        guard (0...targetSession.pageIDs.count).contains(at) else { throw OperationError(code: .unsupportedContent) }
        let request = command(.pages(command: .insert(sources: [pageSelection(input.source, pages: pages)], at: at)),
                              on: target, additional: [input.source])
        let result = try await reader.pages(request)
        if let failure = result.failure { throw failure }
        let destination = result.mapping.destination
        guard let session = result.session, session.sessionID == target.sessionID,
              destination.sessionID == target.sessionID, destination.baseRevisionID == target.revisionID,
              destination.newRevisionID != target.revisionID, session.currentRevisionID == destination.newRevisionID,
              session.revisions.contains(where: {
                  $0.revisionID == destination.newRevisionID && $0.parentRevisionID == target.revisionID
                      && $0.verificationState == .verified
              }) else {
            throw OperationError(code: .verificationFailed)
        }
        try await publishRevision(session, selected: output, job: job, inputs: [input],
                                  checking: [input.source], into: &attempt)
        if attempt.failure == nil {
            attempt.targetCommit = .init(sessionID: target.sessionID, revisionID: destination.newRevisionID)
        }
    }

    func move(_ input: JobInput, job: BatchJob, pages: [PageID], target: OperationSourceBinding,
              at: Int, outputs: [FileAccessSelection], into attempt: inout Attempt) async throws {
        guard outputs.count == 2, let sourceOutput = outputs.first, let targetOutput = outputs.last,
              sourceOutput.selectedURL?.lastPathComponent == input.outputName,
              let targetName = targetOutput.selectedURL?.lastPathComponent else {
            throw OperationError(code: .permissionDenied)
        }
        try distinctOutputs(outputs)
        _ = try await source(target, operationID: job.jobID)
        for output in outputs { try await preflight(output) }
        let result = try await reader.movePages(.init(operationID: UUID(), source: pageSelection(input.source, pages: pages),
            destination: target, at: at, sourceOutput: sourceOutput, destinationOutput: targetOutput))
        guard result.sessions.count == 2, result.publications.count == 2 else { throw OperationError(code: .recoveryRequired) }
        let publications = result.publications
        for (index, base) in [input.source, target].enumerated() {
            let observation = publications[index]
            let session = result.sessions[index]
            guard session.sessionID == base.sessionID, observation.sessionID == base.sessionID,
                  observation.selectionID == outputs[index].id, session.currentRevisionID == observation.revision.revisionID,
                  session.revisions.contains(where: { $0.revisionID == observation.revision.revisionID
                      && $0.contentHash == observation.revision.contentHash && $0.verificationState == .verified }) else {
                throw OperationError(code: .recoveryRequired)
            }
        }
        let bindings = publications.map { OperationSourceBinding(sessionID: $0.sessionID, revisionID: $0.revision.revisionID) }
        let evidence = BatchMoveEvidence(transaction: result.transaction,
            source: .init(binding: bindings[0], contentHash: publications[0].revision.contentHash, selectedName: input.outputName),
            destination: .init(binding: bindings[1], contentHash: publications[1].revision.contentHash, selectedName: targetName))
        try evidence.validate(input: input, destination: target, at: at, pages: pages, outputs: [], completed: false)
        attempt.move = evidence
        if let error = result.postCommitFailure { attempt.record(error.code) }
        for (index, publication) in publications.enumerated() {
            if let error = publication.failure { attempt.record(error.code) }
            if let receipt = publication.receipt {
                do {
                    guard receipt.outputSHA256 == publication.revision.contentHash else {
                        throw OperationError(code: .recoveryRequired)
                    }
                    try append(receipt, selected: outputs[index], expectedID: receipt.transactionID,
                        job: job, inputs: [input], resultRevision: bindings[index], into: &attempt)
                } catch { attempt.record(.recoveryRequired) }
            } else if publication.failure == nil && result.postCommitFailure == nil {
                attempt.record(.recoveryRequired)
            }
        }
        if attempt.failure == nil { attempt.targetCommit = evidence.destination.binding }
    }

    func pageSelection(_ source: OperationSourceBinding, pages: [PageID]) -> PageSelection {
        .init(source: source, range: .init(pageIDs: pages))
    }

    func distinctOutputs(_ outputs: [FileAccessSelection]) throws {
        let urls = outputs.compactMap { $0.selectedURL?.standardizedFileURL }
        guard urls.count == outputs.count else { throw OperationError(code: .permissionDenied) }
        guard Set(outputs.map(\.id)).count == outputs.count,
              Set(urls).count == outputs.count else { throw OperationError(code: .nameCollision) }
    }

    func command(_ command: DocumentCommand, on source: OperationSourceBinding,
                 additional: [OperationSourceBinding] = []) -> OperationRequest {
        let id = UUID()
        return .init(operationID: id, sessionID: source.sessionID, expectedRevisionID: source.revisionID,
            command: command, idempotencyKey: id, additionalSources: additional)
    }
}
