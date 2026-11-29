import CoreGraphics
import Foundation
import Observation

/// The reader and the worker use different origins. A region in the T078
/// command is in top-left, rotated crop-relative PDF points, at any reader zoom.
nonisolated enum RedactionRegion {
    static func make(from start: CGPoint, to end: CGPoint, geometry: PageGeometry,
                     displayedIn page: CGRect) -> PDFRect? {
        let visible = ReaderPageTransform.visibleBox(geometry)
        let crop = geometry.cropBox
        guard visible == CGRect(x: crop.x, y: crop.y, width: crop.width, height: crop.height),
              page.contains(start), page.contains(end) else { return nil }
        let swapped = geometry.rotationDegrees % 180 != 0
        let points = CGRect(x: 0, y: 0, width: swapped ? crop.height : crop.width,
                            height: swapped ? crop.width : crop.height)
        guard let a = try? ReaderPageTransform.pdfPoint(start, geometry: geometry, in: page),
              let b = try? ReaderPageTransform.pdfPoint(end, geometry: geometry, in: page),
              let p = try? ReaderPageTransform.point(a, geometry: geometry, in: points),
              let q = try? ReaderPageTransform.point(b, geometry: geometry, in: points) else { return nil }
        let left = max(0, floor(min(p.x, q.x)))
        let top = max(0, floor(min(p.y, q.y)))
        let right = min(points.width, ceil(max(p.x, q.x)))
        let bottom = min(points.height, ceil(max(p.y, q.y)))
        guard abs(p.x - q.x) >= 1, abs(p.y - q.y) >= 1, right > left, bottom > top else { return nil }
        return PDFRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    static func outline(_ region: PDFRect, geometry: PageGeometry, displayedIn page: CGRect) -> CGRect {
        let crop = geometry.cropBox
        let swapped = geometry.rotationDegrees % 180 != 0
        let xScale = page.width / (swapped ? crop.height : crop.width)
        let yScale = page.height / (swapped ? crop.width : crop.height)
        return CGRect(x: page.minX + region.x * xScale, y: page.minY + region.y * yScale,
                      width: region.width * xScale, height: region.height * yScale)
    }
}

@MainActor @Observable final class SecurityViewModel {
    nonisolated struct Source: Equatable {
        let session: SessionID
        let revision: RevisionBinding
        let permissions: PermissionSnapshot

        @MainActor init?(_ reader: ReaderDocumentState) {
            let document = reader.model.snapshot
            guard reader.canRead, let display = reader.displayPayload, display.sessionID == document.sessionID,
                  display.revisionID == document.currentRevisionID, display.permissions == document.permissionSnapshot else { return nil }
            session = document.sessionID
            revision = .init(revisionID: display.revisionID, contentHash: display.contentHash)
            permissions = document.permissionSnapshot
        }

        func permits(_ action: Action) -> Bool {
            guard !permissions.encrypted, (try? permissions.authorize(.edit)) != nil else { return false }
            return action == .protect || (try? permissions.authorize(.copy)) != nil
        }

        func request(_ command: DocumentCommand) -> OperationRequest {
            .init(operationID: UUID(), sessionID: session, expectedRevisionID: revision.revisionID,
                  command: command, idempotencyKey: UUID())
        }
    }

    nonisolated enum Action: String, Equatable {
        case protect = "Protect PDF"
        case redact = "Review Redactions"
        case sanitize = "Sanitize PDF"
    }

    nonisolated struct Review: Identifiable, Equatable {
        let id = UUID()
        let action: Action
        let source: Source
    }

    enum Decision {
        case protect(ProtectionUsageRestrictions, EphemeralPDFCredential, EphemeralPDFCredential)
        case redact(SanitizedRasterManifest)
        case sanitize
    }

    private(set) var source: Source?
    private(set) var draft: RedactionMarkDraft?
    private(set) var marking = false
    private(set) var manifest: SanitizedRasterManifest?
    private(set) var operationID: UUID?
    private(set) var status: String?
    private(set) var error: String?
    private(set) var cancelling = false
    private(set) var pending: (Source, Decision)?
    var sheet: Review?
    var marks: [RedactionMark] { draft?.marks ?? [] }

    func synchronize(_ current: Source?) {
        guard current != source else { return }
        let invalidated = !marks.isEmpty || sheet != nil || pending != nil
        source = current
        draft = current.map { .init(sessionID: $0.session, baseRevision: $0.revision, marks: []) }
        marking = false
        dismissReview()
        if operationID == nil {
            status = nil
            error = invalidated ? "The document changed. Review the current PDF before continuing." : nil
        }
    }

    func toggleMarking() {
        marking.toggle()
        error = nil
    }

    func add(_ bounds: PDFRect, page: PageID, source current: Source) {
        guard marking, operationID == nil, source == current, let draft else { return }
        let mark = RedactionMark(markID: UUID(), pageID: page, target: .region(bounds))
        do {
            self.draft = try draft.adding(mark, for: current.revision)
            manifest = nil
            status = nil
            error = nil
        } catch {
            self.error = "This rectangle could not be marked. Use a smaller, separate region."
        }
    }

    func remove(_ mark: RedactionMark) {
        guard let source, let draft, let updated = try? draft.removing(markID: mark.markID, for: source.revision) else { return }
        self.draft = updated
        manifest = nil
        status = nil
        error = nil
    }

    func clearMarks() {
        guard let source else { return }
        draft = .init(sessionID: source.session, baseRevision: source.revision, marks: [])
        manifest = nil
        status = nil
        error = nil
    }

    func open(_ action: Action) {
        guard let source else { return }
        marking = false
        status = nil
        error = nil
        sheet = Review(action: action, source: source)
    }

    func accept(_ decision: Decision, for review: Review) {
        guard sheet == review, source == review.source else { return }
        pending = (review.source, decision)
        sheet = nil
    }

    func takeDecision() -> (Source, Decision)? {
        defer { dismissReview() }
        return pending
    }

    func dismissReview() {
        sheet = nil
        pending = nil
        manifest = nil
    }

    func prepare(in window: ReaderWindowState, source current: Source) async {
        guard matches(current, in: window), current.permits(.redact), !marks.isEmpty,
              !window.application.requiresRecovery,
              let service = window.application.service, window.application.beginCommand() else { return }
        defer { window.application.admission.end(); finish() }
        marking = false
        manifest = nil
        let command = RedactionPrepareCommand(revisionID: current.revision.revisionID, marks: marks,
                                              render: .init(dpi: 72, edgeMarginPixels: 2))
        let request = current.request(.redact(command: .prepare(command)))
        begin(request, status: "Preparing redaction review…")
        do {
            let review = try await service.prepareRedaction(request)
            guard !cancelling else { throw OperationError(code: .cancelled) }
            guard matches(current, in: window), review.baseRevision == current.revision, marks == command.marks,
                  review.marks == command.marks, review.render == command.render,
                  review.operationID == request.operationID, review.purpose == .redaction else {
                throw OperationError(code: .revisionConflict)
            }
            _ = try review.manifestSHA256()
            manifest = review
            open(.redact)
        } catch {
            fail(error, action: .redact, saving: false, in: window)
        }
    }

    func save(_ decision: Decision, in window: ReaderWindowState, source current: Source) async {
        let action: Action
        switch decision {
        case .protect: action = .protect
        case .redact(let review):
            guard review.baseRevision == current.revision, review.marks == marks else {
                error = "The document or marks changed. Review the current PDF before continuing."
                return
            }
            action = .redact
        case .sanitize: action = .sanitize
        }
        guard matches(current, in: window), current.permits(action), let reader = window.active,
              let nativeWindow = window.nativeWindow, let service = window.application.service,
              !window.application.requiresRecovery, window.application.beginCommand() else {
            error = "The document changed or is busy. Review the current PDF before continuing."
            return
        }
        defer { window.application.admission.end(); finish() }
        self.error = nil
        status = "Choosing where to save the new copy…"
        let suffix = switch action {
        case .protect: " protected"
        case .redact: " redacted"
        case .sanitize: " sanitized"
        }
        let name = (reader.title as NSString).deletingPathExtension + suffix + ".pdf"
        guard let destination = await ReaderPanels.save(in: nativeWindow, title: reader.title, outputName: name,
            review: action.rawValue, report: { [weak self] in self?.error = $0 }) else {
            status = "Save cancelled."
            self.error = nil
            return
        }

        do {
            guard matches(current, in: window) else { throw OperationError(code: .revisionConflict) }
            let revisionID = current.revision.revisionID
            let receipt: OutputPublicationReceipt
            switch decision {
            case .protect(let restrictions, let user, let owner):
                let request = current.request(.protect(.init(revisionID: revisionID, command: .apply(restrictions))))
                begin(request, status: "Verifying password protection and saving a copy…")
                receipt = try await service.applyProtectionAndSaveCopy(request, user: user, owner: owner, destination: destination)
            case .redact(let review):
                guard review.baseRevision == current.revision, review.marks == marks else {
                    throw OperationError(code: .revisionConflict)
                }
                let digest = try review.manifestSHA256()
                let consent = RedactionLossConsent(manifestSHA256: digest, acknowledgedLosses: review.disclosedLosses,
                    originalsAndBackupsRemainUnsanitized: true)
                let request = current.request(.redact(command: .apply(.init(revisionID: revisionID,
                    manifestSHA256: digest, consent: consent))))
                begin(request, status: "Verifying redaction and saving a copy…")
                receipt = try await service.applyRedactionAndSaveCopy(request, manifest: review, destination: destination)
            case .sanitize:
                let consent = SanitizationConsent(revisionID: revisionID, classes: [.metadata], acknowledgesIrreversibility: true)
                let request = current.request(.sanitize(.init(revisionID: revisionID, classes: [.metadata], consent: consent)))
                begin(request, status: "Verifying metadata removal and saving a copy…")
                let result = try await service.sanitizeAndSaveCopy(request, destination: destination)
                guard result.scope.operationID == request.operationID, result.scope.baseRevision == current.revision,
                      result.scope.requestedClasses == [.metadata], result.scope.verifiedRemovedClasses == [.metadata],
                      result.scope.unprovableClasses.isEmpty, result.scope.mode == .verifiedClassRemoval,
                      result.scope.originalsAndBackupsRemainUnsanitized else {
                    throw OperationError(code: .verificationFailed)
                }
                receipt = result.receipt
            }
            guard receipt.transactionID == operationID, receipt.byteCount > 0, receipt.backupURL == nil, receipt.cleanupWarning == nil else {
                throw OperationError(code: .verificationFailed)
            }
            let message = switch action {
            case .protect: "Verified protected copy saved."
            case .redact: "Verified redacted copy saved."
            case .sanitize: "Verified copy saved with document-information metadata removed."
            }
            status = message
            reader.announce(message)
        } catch {
            fail(error, action: action, saving: true, in: window)
        }
    }

    func cancelOperation(in window: ReaderWindowState) {
        guard let operationID, !cancelling, let service = window.application.service else { return }
        cancelling = true
        status = "Waiting for cancellation…"
        Task { await service.cancel(operationID) }
    }

    private func matches(_ binding: Source, in window: ReaderWindowState) -> Bool {
        guard !window.selectionFailed, let reader = window.active, reader.canRead else { return false }
        return source == binding && Source(reader) == binding
    }

    private func begin(_ request: OperationRequest, status: String) {
        operationID = request.operationID
        self.status = status
        error = nil
    }

    private func finish() {
        operationID = nil
        cancelling = false
    }

    private func fail(_ failure: any Error, action: Action, saving: Bool, in window: ReaderWindowState) {
        window.application.recordFailure(failure)
        status = nil
        let code = (failure as? OperationError)?.code
        let message: String
        switch code {
        case .cancelled:
            status = saving ? "Save cancelled." : "Redaction review cancelled."
            return
        case .revisionConflict: message = "The document or marks changed. Review the current PDF before continuing."
        case .sourceChanged: message = "The selected original changed. Reopen it before continuing."
        case .verificationFailed: message = "The operation could not be verified."
        case .unsupportedContent, .resourceLimit:
            message = switch action {
            case .protect: "Protection could not be applied within the supported PDF and permission profile."
            case .redact: "This PDF or mark arrangement is outside the supported rectangle redaction profile."
            case .sanitize: "Metadata removal is available for supported, unsigned, single-page PDFs up to 4 KiB with a classic cross-reference table."
            }
        case .recoveryRequired, .workerCrashed:
            message = saving
                ? "The save could not be confirmed. Check the selected destination and recover the document worker before retrying."
                : "The document worker needs recovery before another review."
        case .fidelityRequiresReview:
            message = "This PDF may contain a certificate signature or need additional fidelity review. The operation stopped."
        case .diskFull: message = "There is not enough disk space to save the copy."
        default: message = ReaderWindowState.message(for: failure)
        }
        error = message
        window.active?.announce(message)
    }
}
