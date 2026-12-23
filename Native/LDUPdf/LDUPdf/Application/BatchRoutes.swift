import AppKit
import Foundation

extension BatchCoordinator {
    func route(_ input: JobInput, in job: BatchJob, session: DocumentSession, target: OperationSourceBinding?,
               outputs: [FileAccessSelection],
               selections: Selections, attempt: inout Attempt) async throws {
        let selection = job.intent.selection(for: input.inputID)
        switch (job.intent.operation, selection) {
        case (.split, .ranges(let ranges)):
            try await split(input, job: job, session: session, ranges: ranges, outputs: outputs, into: &attempt)
            return
        case (.move(_, _, let at), .pages(let pages)):
            guard let target else { throw OperationError(code: .verificationFailed) }
            try await move(input, job: job, pages: pages, target: target, at: at, outputs: outputs, into: &attempt)
            return
        case (.convert(let format, _), .pages(let pages)):
            guard let options = selections.conversionOptions[input.inputID], options.format == format else {
                throw OperationError(code: .unsupportedFormat)
            }
            try await convert(input, job: job, options: options, ordinals: ordinals(pages, in: session),
                              outputs: outputs, selections: selections, into: &attempt)
            return
        case (.print(let settings), _):
            guard outputs.isEmpty, let window = selections.printWindow else {
                throw OperationError(code: .permissionDenied)
            }
            let pages = try pageIDs(selection, in: session)
            try await print(input, job: job, pages: pages, settings: settings, window: window, into: &attempt)
            return
        default:
            break
        }

        let output = try destination(outputs, named: input.outputName)
        do {
            try await preflight(output)
        } catch let error as OperationError where error.code == .nameCollision {
            // At this boundary preflight has observed the selected leaf and no worker has run for this row.
            if case .compress(.lossless) = job.intent.operation {
                attempt.existingDestinationBeforeDispatch = true
            }
            throw error
        }
        switch (job.intent.operation, selection) {
        case (.create(.singlePDF), nil):
            try await create(input, job: job, session: session, sourceSelection: selections.creationSources[input.inputID],
                             output: output, review: selections.reviewCreation, into: &attempt)
        case (.insert(_, _, let at), .pages(let pages)):
            guard let target else { throw OperationError(code: .verificationFailed) }
            try await insert(input, job: job, pages: pages, target: target, at: at, output: output, into: &attempt)
        case (.compress(let settings), _):
            let prepared = try await CompressionCoordinator(reader: reader).preview(input.source.sessionID,
                revision: input.source.revisionID, settings: settings)
            guard prepared.preview.request.revisionID == input.source.revisionID,
                  prepared.preview.request.settings == settings,
                  prepared.preview.candidateBytes == prepared.pdfBytes.count else {
                throw OperationError(code: .verificationFailed)
            }
            if case .lossy = settings {
                guard let confirm = selections.confirmLossyCompression else {
                    throw OperationError(code: .fidelityRequiresReview)
                }
                try Task.checkCancellation()
                let accepted = await confirm(input, prepared.preview)
                try Task.checkCancellation()
                guard accepted else { throw OperationError(code: .fidelityRequiresReview) }
            }
            // Consent covers this prepared candidate and this row's selected output.
            try Task.checkCancellation()
            try await publishVerified(prepared.pdfBytes, hash: prepared.preview.candidateSHA256, base: input.source,
                                      selected: output, job: job, inputs: [input], into: &attempt)
        case (.encrypt(let openingPassword, let canPrint), _):
            guard openingPassword, let protection = selections.protection[input.inputID],
                  protection.restrictions.canPrint == canPrint else {
                throw OperationError(code: openingPassword ? .permissionDenied : .unsupportedContent)
            }
            try await encrypt(input, job: job, protection: protection, output: output, into: &attempt)
        case (.ocr(let mode, let languages, _), .pages(let pages)):
            try await ocr(input, job: job, mode: mode, languages: languages, ordinals: ordinals(pages, in: session),
                          output: output, review: selections.reviewOCR, into: &attempt)
        case (.removeSupportedElement(.annotation, let id), _):
            let removed = try await reader.review(session: input.source.sessionID, revision: input.source.revisionID,
                command: .deleteAnnotations(annotationIDs: [id]), operationID: UUID())
            guard removed.annotationID == id, removed.delta.baseRevisionID == input.source.revisionID,
                  removed.session.currentRevisionID == removed.delta.newRevisionID else {
                throw OperationError(code: .verificationFailed)
            }
            try await publishRevision(removed.session, selected: output, job: job, inputs: [input], into: &attempt)
        case (.removeSupportedElement(.attachment, let id), _):
            guard let element = selections.attachmentRemovals[input.inputID],
                  case .attachment(let descriptor) = element.payload, descriptor.resourceID == id,
                  element.token.sessionID == input.source.sessionID, element.token.revisionID == input.source.revisionID,
                  session.pageIDs.contains(element.token.pageID) else {
                throw OperationError(code: .revisionConflict)
            }
            try element.editability.authorizeEditing(using: session.permissionSnapshot)
            let point = PDFPoint(x: element.bounds.lowerLeft.x / 2 + element.bounds.upperRight.x / 2,
                                 y: element.bounds.lowerLeft.y / 2 + element.bounds.upperRight.y / 2)
            let hit = try await reader.editor(session: input.source.sessionID, revision: input.source.revisionID,
                input: .hit(page: element.token.pageID, point: point, kind: .link), operationID: UUID())
            guard case .elements(let observed) = hit, observed.contains(element) else {
                throw OperationError(code: .revisionConflict)
            }
            try await applyEditor(.removeElement(token: element.token), options: .forRemoval(element.token),
                                  input: input, job: job, output: output, into: &attempt)
        case (.removeSupportedElement(.link, let id), _):
            try await removeLink(id, selection: selections.linkRemovals[input.inputID], input: input,
                                 job: job, session: session, output: output, into: &attempt)
        case (.addWatermark, _), (.addBackground, _), (.addHeader, _), (.addFooter, _), (.addBates, _),
             (.removeWatermark, _), (.removeBackground, _), (.removeHeader, _), (.removeFooter, _), (.removeBates, _):
            try await editPresentation(input, job: job, session: session, selections: selections, output: output, into: &attempt)
        default:
            throw OperationError(code: .unsupportedContent)
        }
    }

    private func removeLink(_ id: UUID, selection: LinkRemoval?, input: JobInput, job: BatchJob,
                            session: DocumentSession, output: FileAccessSelection, into attempt: inout Attempt) async throws {
        guard let selection, selection.jobID == job.jobID, selection.inputID == input.inputID else {
            throw OperationError(code: .revisionConflict)
        }
        let token = selection.token
        try token.validatePayload()
        guard token.sessionID == input.source.sessionID, token.revisionID == input.source.revisionID,
              session.pageIDs.contains(token.pageID), token.engineObjectLocator.hasPrefix("t035:annotation:"),
              token.boundingQuads.count == 1, let bounds = token.boundingQuads.first,
              LinkRemoval.elementID(for: token) == id else {
            throw OperationError(code: .revisionConflict)
        }
        let point = PDFPoint(x: bounds.lowerLeft.x / 2 + bounds.upperRight.x / 2,
                             y: bounds.lowerLeft.y / 2 + bounds.upperRight.y / 2)
        let hit = try await reader.editor(session: input.source.sessionID, revision: input.source.revisionID,
            input: .hit(page: token.pageID, point: point, kind: .link), operationID: UUID())
        guard case .elements(let observed) = hit,
              let link = observed.first(where: { $0.kind == .link && $0.token == token }) else {
            throw OperationError(code: .revisionConflict)
        }
        try link.editability.authorizeEditing(using: session.permissionSnapshot)
        try await applyEditor(.removeElement(token: token), options: .content(resource: nil),
                              input: input, job: job, output: output, into: &attempt)
    }

    private func pageIDs(_ selection: BatchPageSelection?, in session: DocumentSession) throws -> [PageID] {
        if selection == nil { return session.pageIDs }
        guard case .pages(let pages) = selection else { throw OperationError(code: .unsupportedContent) }
        _ = try ordinals(pages, in: session)
        return pages
    }

    private func ordinals(_ pages: [PageID], in session: DocumentSession) throws -> [Int] {
        let index = Dictionary(uniqueKeysWithValues: session.pageIDs.enumerated().map { ($0.element, $0.offset) })
        return try pages.map {
            guard let ordinal = index[$0] else { throw OperationError(code: .revisionConflict) }
            return ordinal
        }
    }

    private func encrypt(_ input: JobInput, job: BatchJob, protection: Protection, output: FileAccessSelection,
                         into attempt: inout Attempt) async throws {
        let request = command(.protect(.init(revisionID: input.source.revisionID, command: .apply(protection.restrictions))),
                              on: input.source)
        let receipt: OutputPublicationReceipt
        do {
            receipt = try await reader.applyProtectionAndSaveCopy(request, user: protection.user, owner: protection.owner,
                                                                 destination: output)
        } catch {
            attempt.record(Self.failure(error))
            guard let observation = reader.publicationRequiringInspection, observation.sessionID == input.source.sessionID,
                  observation.revision.revisionID == input.source.revisionID,
                  observation.receipt.transactionID == request.operationID else { return }
            receipt = observation.receipt
        }
        try append(receipt, selected: output, expectedID: request.operationID, job: job, inputs: [input], into: &attempt)
    }

    private func create(_ input: JobInput, job: BatchJob, session: DocumentSession, sourceSelection: FileAccessSelection?,
                        output: FileAccessSelection,
                        review: (@MainActor (JobInput, PDFCreationCoordinator.Review) async throws -> Bool)?,
                        into attempt: inout Attempt) async throws {
        guard let selected = sourceSelection, selected.role == .sourceRead, selected.bookmark.isEmpty else {
            throw OperationError(code: .permissionDenied)
        }
        guard let review else { throw OperationError(code: .fidelityRequiresReview) }
        guard output.selectedOutputURL?.pathExtension.lowercased() == "pdf" else {
            throw OperationError(code: .unsupportedFormat)
        }
        let (original, fingerprint) = try await reader.selectedSource(session, operationID: job.jobID)
        guard selected.id == original.id, selected.selectedURL == original.selectedURL else {
            throw OperationError(code: .permissionDenied)
        }
        let binding = input.source
        let canonical = try await reader.presentationSnapshot(session: binding.sessionID, revision: binding.revisionID,
                                                              includePDFBytes: false)
        try canonical.permissions.authorize(.copy)
        guard let identity = session.sourceIdentity, fingerprint.sha256 == canonical.contentHash else {
            // T063 accepts the selected file descriptor. Edited private
            // bytes cannot be used as though they were the selected file.
            throw OperationError(code: .providerUnqualified)
        }
        let inspected = try await reader.pdfCreation.inspectPDF(selected,
            expected: (revision: .init(revisionID: binding.revisionID, contentHash: canonical.contentHash),
                       identity: identity))
        guard inspected.manifest.pageIDs.count == canonical.pageManifest.pageIDs.count else {
            throw OperationError(code: .verificationFailed)
        }
        let result = try await reader.pdfCreation.create([.selected(.init(selection: selected, format: .pdf, pdf: inspected))],
            combination: .combined, destinations: [output], requireReview: true, reportCleanupWarning: true) { disclosures in
                guard disclosures.count == 1, let disclosure = disclosures.first, disclosure.destinationID == output.id else {
                    throw OperationError(code: .verificationFailed)
                }
                guard try await review(input, disclosure) else { return false }
                let request = self.reader.localRequest(binding.sessionID, binding.revisionID, job.jobID)
                let current = try await self.reader.current(request)
                guard current == session else { throw OperationError(code: .revisionConflict) }
                let (currentSelection, currentFingerprint) = try await self.reader.selectedSource(current, operationID: job.jobID)
                guard currentSelection.id == selected.id, currentSelection.selectedURL == selected.selectedURL,
                      currentFingerprint == fingerprint else {
                    throw OperationError(code: .sourceChanged)
                }
                let verified = try await self.reader.presentationSnapshot(session: binding.sessionID,
                    revision: binding.revisionID, includePDFBytes: false)
                guard verified.contentHash == canonical.contentHash else { throw OperationError(code: .revisionConflict) }
                return true
            }
        guard result.published.count <= 1 else { throw OperationError(code: .recoveryRequired) }
        if let published = result.published.first {
            guard published.destinationID == output.id,
                  published.candidate.artifact.contentHash == published.receipt.outputSHA256,
                  published.candidate.artifact.byteCount == published.receipt.byteCount else {
                throw OperationError(code: .recoveryRequired)
            }
            try append(published.receipt, selected: output, expectedID: published.operationID,
                       job: job, inputs: [input], into: &attempt)
        } else if result.failure == nil {
            throw OperationError(code: .verificationFailed)
        }
        if let failure = result.failure { attempt.record(failure.code) }
    }

    private func convert(_ input: JobInput, job: BatchJob, options: ConversionOptions, ordinals: [Int],
                         outputs: [FileAccessSelection], selections: Selections,
                         into attempt: inout Attempt) async throws {
        let separateRaster: Bool
        switch options {
        case .png, .jpeg, .gif: separateRaster = true
        case .tiff(let settings): separateRaster = settings.frames == "separate"
        default: separateRaster = false
        }
        let numberedCSV = options.format == .csv &&
            (outputs.count > 1 || outputs.first?.selectedOutputURL?.lastPathComponent != input.outputName)
        if separateRaster && ordinals.count > 1 {
            guard outputs.count == ordinals.count else { throw OperationError(code: .permissionDenied) }
            try requireNumberedOutputs(outputs, baseName: input.outputName)
        } else if numberedCSV {
            try requireNumberedOutputs(outputs, baseName: input.outputName)
        } else {
            _ = try destination(outputs, named: input.outputName)
        }
        for output in outputs { try await preflight(output) }
        guard let first = outputs.first else { throw OperationError(code: .permissionDenied) }
        let operation = reader.localRequest(input.source.sessionID, input.source.revisionID, UUID())
        var export = ConversionCoordinator.Input(operation: operation, pages: ordinals, options: options, destination: first)
        let result = try await reader.performT101(operation, input: .t101Export(export))
        guard case .t101Export(var progress) = result else { throw OperationError(code: .verificationFailed) }
        if case .table(let binding, let lines, let token) = progress {
            guard options.format == .csv else { throw OperationError(code: .verificationFailed) }
            try Task.checkCancellation()
            guard let review = selections.reviewSingleConversion,
                  try await review(input, first, .init(table: lines)) else {
                throw OperationError(code: .fidelityRequiresReview)
            }
            try Task.checkCancellation()
            export.work = .confirmedTable(binding, token)
            let envelope = reader.localRequest(input.source.sessionID, input.source.revisionID, UUID())
            guard case .t101Export(let confirmed) = try await reader.performT101(envelope, input: .t101Export(export)) else {
                throw OperationError(code: .verificationFailed)
            }
            progress = confirmed
        }
        guard case .prepared(let prepared) = progress else { throw OperationError(code: .verificationFailed) }
        if options.format == .html {
            guard prepared.artifacts.count == ordinals.count + 1 else {
                throw OperationError(code: .verificationFailed)
            }
        } else if options.format == .csv {
            guard prepared.artifacts.count == outputs.count,
                  numberedCSV == (prepared.artifacts.count > 1) else {
                throw OperationError(code: .permissionDenied)
            }
        } else if prepared.artifacts.count != outputs.count {
            throw OperationError(code: .providerUnqualified)
        }
        try Task.checkCancellation()
        if separateRaster && outputs.count > 1 {
            guard let review = selections.reviewRasterConversion,
                  try await review(input, outputs, prepared.fidelity) else {
                throw OperationError(code: .fidelityRequiresReview)
            }
        } else if prepared.fidelity.contains(where: { $0.state != .observed }) {
            guard let review = selections.reviewSingleConversion,
                  try await review(input, first, .init(fidelity: prepared.fidelity)) else {
                throw OperationError(code: .fidelityRequiresReview)
            }
        }
        let session = try await source(input.source, operationID: job.jobID)
        guard prepared.binding.revisionID == input.source.revisionID,
              session.revisions.contains(where: { $0.revisionID == prepared.binding.revisionID
                  && $0.contentHash == prepared.binding.contentHash }) else {
            throw OperationError(code: .revisionConflict)
        }
        if options.format == .html {
            export.work = .publish(prepared, captureHTMLReceipts: true)
            let envelope = reader.localRequest(input.source.sessionID, input.source.revisionID, UUID())
            guard case .t101Export(.finished(let outcome)) = try await reader.performT101(envelope, input: .t101Export(export)) else {
                throw OperationError(code: .verificationFailed)
            }
            attempt.htmlFolderResidue = outcome.htmlFolderResidue
            for publication in outcome.htmlPublications {
                try append(publication.receipt, selected: first, expectedID: publication.operationID,
                           job: job, inputs: [input], publishedName: publication.name, into: &attempt)
            }
            if let failure = outcome.failure { attempt.record(failure) }
            if let warning = outcome.cleanupWarning { attempt.record(warning) }
            return
        }
        for (bytes, output) in zip(prepared.artifacts, outputs) {
            let hash = await Task.detached { FoundationStageHostIO.hash(bytes) }.value
            try await publishVerified(bytes, hash: hash, base: input.source, selected: output,
                                      job: job, inputs: [input], into: &attempt)
            if attempt.failure != nil { return }
        }
    }

    private func requireNumberedOutputs(_ outputs: [FileAccessSelection], baseName: String) throws {
        try distinctOutputs(outputs)
        let base = baseName as NSString
        let suffix = base.pathExtension.isEmpty ? "" : ".\(base.pathExtension)"
        for (index, output) in outputs.enumerated() {
            let name = "\(base.deletingPathExtension)-\(index + 1)\(suffix)"
            guard output.selectedOutputURL?.lastPathComponent == name else {
                throw OperationError(code: .permissionDenied)
            }
        }
    }

    private func ocr(_ input: JobInput, job: BatchJob, mode: OCRMode, languages: [String], ordinals: [Int],
                     output: FileAccessSelection, review: OCRCoordinator.Review?, into attempt: inout Attempt) async throws {
        guard languages.count == 1, let language = languages.first else {
            throw OperationError(code: .languageUnsupported)
        }
        let coordinator = OCRCoordinator(reader: reader)
        let capabilities = try await coordinator.capabilities(input.source.sessionID, revision: input.source.revisionID)
        let revision = capabilities.revisions.filter {
            (mode == .searchable ? $0.searchable : $0.editable).contains(language)
        }.map(\.revision).max()
        guard let revision else { throw OperationError(code: .languageUnsupported) }
        let result = try await coordinator.apply(input.source.sessionID, revision: input.source.revisionID, pages: ordinals,
            mode: mode, language: language, visionRevision: revision, review: review ?? { _ in false })
        switch result {
        case .committed(let session, let warning):
            if let warning { throw OperationError(code: warning) }
            try await publishRevision(session, selected: output, job: job, inputs: [input], into: &attempt)
        case .needsReview: throw OperationError(code: .fidelityRequiresReview)
        case .unchanged: throw OperationError(code: .unsupportedContent)
        }
    }

    private func print(_ input: JobInput, job: BatchJob, pages: [PageID], settings: PrintSettings,
                       window: NSWindow, into attempt: inout Attempt) async throws {
        let selection = try PrintSelection(source: input.source, pageIDs: pages)
        let request = try PrintRequest(selections: [selection], settings: settings)
        // Batch holds the same app admission across rows. These are the native
        // preview and confirmation closures used by PrintCoordinator's window route.
        let coordinator = PrintCoordinator(readSession: { id in
            guard id == input.source.sessionID else { throw OperationError(code: .revisionConflict) }
            return try await self.source(input.source, operationID: job.jobID)
        }, readPresentation: {
            try await self.reader.presentationSnapshot(session: $0.sessionID, revision: $0.revisionID, includePDFBytes: false)
        }, render: {
            try await self.reader.renderPage(session: $0.sessionID, revision: $0.revisionID, viewport: $1)
        }, review: {
            try await AppKitPrintHandoff.review($0, in: window)
        }, confirm: {
            try await AppKitPrintHandoff.confirm($0, in: window)
        })
        switch try await coordinator.print(request, checkIntent: { try Task.checkCancellation() }) {
        case .cancelledBeforeHandoff: attempt.record(.cancelled)
        case .accepted(let id, let cancellationRequested):
            attempt.print = .init(submissionID: id, jobID: job.jobID, inputID: input.inputID,
                                  selection: selection, settings: settings)
            if cancellationRequested { attempt.record(.cancelled) }
        case .unconfirmedAfterHandoff(let cancellationRequested):
            attempt.record(cancellationRequested ? .cancelled : .verificationFailed)
        }
    }
}
