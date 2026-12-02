import Foundation

extension BatchCoordinator {
    func destination(_ selections: [FileAccessSelection], named name: String) throws -> FileAccessSelection {
        guard selections.count == 1, let selection = selections.first,
              selection.selectedURL?.lastPathComponent == name else {
            throw OperationError(code: .permissionDenied)
        }
        return selection
    }

    func preflight(_ selection: FileAccessSelection) async throws {
        try Task.checkCancellation()
        guard selection.role == .outputWrite, selection.bookmark.isEmpty,
              let url = selection.selectedOutputURL, url.isFileURL, !url.hasDirectoryPath,
              url.path.hasPrefix("/"), !url.pathComponents.contains(".."), !url.path.contains("\u{0000}") else {
            throw OperationError(code: .permissionDenied)
        }
        try BatchValueAdmission.outputName(url.lastPathComponent)
        do {
            let files = OutputPublicationFiles(root: reader.workspaceURL)
            let parent = try await files.retainDestinationParent(url)
            try await files.validateDestination(url, source: nil, directory: parent)
        } catch let error as OperationError {
            throw error
        } catch {
            throw OperationError(code: .destinationUnavailable)
        }
    }

    func append(_ receipt: OutputPublicationReceipt, selected: FileAccessSelection, expectedID: UUID,
                job: BatchJob, inputs: [JobInput], resultRevision: OperationSourceBinding? = nil,
                publishedName: String? = nil, into attempt: inout Attempt) throws {
        try append(receipt, selected: selected, expectedID: expectedID, jobID: job.jobID,
                   inputIDs: inputs.map(\.inputID), resultRevision: resultRevision,
                   publishedName: publishedName, into: &attempt)
    }

    func append(_ receipt: OutputPublicationReceipt, selected: FileAccessSelection, expectedID: UUID,
                jobID: UUID, inputIDs: [UUID], resultRevision: OperationSourceBinding? = nil,
                publishedName: String? = nil, into attempt: inout Attempt) throws {
        guard let url = selected.selectedOutputURL, receipt.transactionID == expectedID,
              receipt.destinationSelectionID == selected.id, let resource = receipt.outputResourceIdentity,
              receipt.backupURL == nil, receipt.byteCount > 0,
              receipt.byteCount <= WorkerTransportCodec.maximumStageBytes,
              !attempt.outputs.contains(where: { $0.receiptID == receipt.transactionID }) else {
            throw OperationError(code: .recoveryRequired)
        }
        do {
            // The publisher verified this inode against the stage under the
            // retained parent. A later pathname lookup could name a different file.
            let identity = SourceIdentity(resourceIdentifier: resource.resourceIdentifier, contentHash: receipt.outputSHA256)
            attempt.outputs.append(try BatchOutputReceipt(receiptID: receipt.transactionID,
                jobID: jobID, inputIDs: inputIDs, name: publishedName ?? url.lastPathComponent,
                identity: identity, byteCount: receipt.byteCount, resultRevision: resultRevision))
        } catch {
            throw OperationError(code: .recoveryRequired)
        }
        if let warning = receipt.cleanupWarning { attempt.record(warning) }
    }

    func publishRevision(_ session: DocumentSession, selected: FileAccessSelection, job: BatchJob, inputs: [JobInput],
                         checking otherSources: [OperationSourceBinding] = [], into attempt: inout Attempt) async throws {
        guard let revision = session.currentRevisionID else { throw OperationError(code: .revisionConflict) }
        let binding = OperationSourceBinding(sessionID: session.sessionID, revisionID: revision)
        let current = try await source(binding, operationID: job.jobID)
        try current.permissionSnapshot.authorize(.copy)
        let snapshot = try await reader.presentationSnapshot(session: binding.sessionID, revision: binding.revisionID)
        try snapshot.permissions.authorize(.copy)
        try await publishVerified(snapshot.readOnlyData, hash: snapshot.contentHash, base: binding, selected: selected,
            job: job, inputs: inputs, checking: otherSources, recordsSavedRevision: true, into: &attempt)
    }

    // Host-only verified artifact adapter for APIs which end at an inspected
    // byte payload or a private revision. OutputPublisher still owns Save As.
    func publishVerified(_ bytes: Data, hash: String, base: OperationSourceBinding, selected: FileAccessSelection,
                         job: BatchJob, inputs: [JobInput], checking otherSources: [OperationSourceBinding] = [],
                         recordsSavedRevision: Bool = false, into attempt: inout Attempt) async throws {
        try Task.checkCancellation()
        guard !bytes.isEmpty, Int64(bytes.count) <= WorkerTransportCodec.maximumStageBytes else {
            throw OperationError(code: .resourceLimit)
        }
        let id = UUID()
        let stage = try await reader.stageT101Artifact(bytes, hash: hash)
        do {
            for binding in otherSources { _ = try await source(binding, operationID: id) }
            let request = reader.localRequest(base.sessionID, base.revisionID, id)
            let session = try await reader.current(request)
            let (sourceSelection, fingerprint) = try await reader.selectedSource(session, operationID: id)
            guard try await reader.current(request) == session else { throw OperationError(code: .revisionConflict) }
            try Task.checkCancellation()
            let receipt = try await reader.exporter.publish(.init(transactionID: id, source: sourceSelection,
                expectedSource: fingerprint, destination: selected,
                artifact: .init(url: stage.url, sha256: hash, byteCount: Int64(bytes.count), verificationID: id),
                intent: .newCopy, reportCleanupWarning: true))
            try append(receipt, selected: selected, expectedID: id, job: job, inputs: inputs, into: &attempt)
            if recordsSavedRevision, attempt.failure == nil {
                do {
                    _ = try await reader.store.recordSavedOutput(sessionID: base.sessionID,
                        expectedBase: .init(revisionID: base.revisionID, contentHash: hash),
                        transactionID: id, receipt: receipt)
                } catch {
                    reader.recordEditorPublicationForInspection(session: base.sessionID,
                        revision: .init(revisionID: base.revisionID, contentHash: hash), receipt: receipt)
                    attempt.record(.recoveryRequired)
                }
            }
        } catch {
            attempt.record(Self.failure(error))
        }
        if !(await reader.cleanupT101Stage(stage)) { attempt.record(.recoveryRequired) }
    }
}
