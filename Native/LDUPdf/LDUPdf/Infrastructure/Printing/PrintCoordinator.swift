import AppKit
import CoreGraphics
import Foundation

/// A single explicit attempt. Acceptance is AppKit's successful spool return.
@MainActor final class PrintCoordinator {
    enum Outcome: Equatable {
        case cancelledBeforeHandoff
        case accepted(submissionID: UUID, cancellationRequested: Bool)
        case unconfirmedAfterHandoff(cancellationRequested: Bool)
    }

    struct NativeResult {
        let accepted: Bool
        let cancelled: Bool
    }

    typealias Handoff = @MainActor () throws -> NativeResult
    typealias Review = @MainActor (PrintSheetView) async throws -> Bool
    typealias Confirm = @MainActor (PrintSheetView) async throws -> Handoff?

    private let readSession: @MainActor (SessionID) async throws -> DocumentSession
    private let readPresentation: @MainActor (OperationSourceBinding) async throws -> ReaderPresentationSnapshot
    private let render: @MainActor (OperationSourceBinding, ReaderRenderRequest) async throws -> ReaderRenderPage
    private let review: Review
    private let confirm: Confirm
    private let application: ReaderApplicationState?
    private var running = false

    convenience init(application: ReaderApplicationState, window: NSWindow) throws {
        guard let service = application.service else { throw OperationError(code: .workerCrashed) }
        self.init(service: service, application: application, review: { [weak window] view in
            guard let window else { throw OperationError(code: .revisionConflict) }
            return try await AppKitPrintHandoff.review(view, in: window)
        }, confirm: { [weak window] view in
            guard let window else { throw OperationError(code: .revisionConflict) }
            return try await AppKitPrintHandoff.confirm(view, in: window)
        })
    }

    // Hosted coverage can run the real service and layout with no system dialogs or spooler.
    convenience init(service: ReaderDocumentService, application: ReaderApplicationState? = nil,
                     review: @escaping Review, confirm: @escaping Confirm) {
        self.init(readSession: { try await service.snapshot(session: $0) },
            readPresentation: {
                try await service.presentationSnapshot(session: $0.sessionID, revision: $0.revisionID, includePDFBytes: false)
            }, render: {
                try await service.renderPage(session: $0.sessionID, revision: $0.revisionID, viewport: $1)
            }, review: review, confirm: confirm, application: application)
    }

    // Value-level controls for permission and provenance failures.
    init(readSession: @escaping @MainActor (SessionID) async throws -> DocumentSession,
         readPresentation: @escaping @MainActor (OperationSourceBinding) async throws -> ReaderPresentationSnapshot,
         render: @escaping @MainActor (OperationSourceBinding, ReaderRenderRequest) async throws -> ReaderRenderPage,
         review: @escaping Review, confirm: @escaping Confirm, application: ReaderApplicationState? = nil) {
        self.readSession = readSession
        self.readPresentation = readPresentation
        self.render = render
        self.review = review
        self.confirm = confirm
        self.application = application
    }

    /// Production holds shared reader admission across all source checks and native panels.
    /// The bridge also checks the live selection and settings generation synchronously.
    func print(_ request: PrintRequest, checkIntent: @MainActor () throws -> Void) async throws -> Outcome {
        guard !running else { throw OperationError(code: .resourceLimit) }
        if let application, !application.beginCommand() { throw OperationError(code: .resourceLimit) }
        running = true
        defer {
            running = false
            application?.admission.end()
        }
        do {
            try Task.checkCancellation()
            try checkIntent()
            let view = try await prepare(request)
            try await revalidate(view)
            try checkIntent()
            try Task.checkCancellation()
            guard try await review(view) else { return .cancelledBeforeHandoff }

            try await revalidate(view)
            try checkIntent()
            try Task.checkCancellation()
            guard let handoff = try await confirm(view) else { return .cancelledBeforeHandoff }

            try await revalidate(view)
            try checkIntent()
            try Task.checkCancellation()
            let id = UUID()
            let result = try handoff()
            let cancelled = Task.isCancelled || result.cancelled
            return result.accepted
                ? .accepted(submissionID: id, cancellationRequested: cancelled)
                : .unconfirmedAfterHandoff(cancellationRequested: cancelled)
        } catch {
            if error is CancellationError || (error as? OperationError)?.code == .cancelled {
                return .cancelledBeforeHandoff
            }
            throw error
        }
    }

    private func prepare(_ request: PrintRequest) async throws -> PrintSheetView {
        try BatchValueAdmission.sources(request.selections.map(\.source))
        let settings = request.settings
        _ = try PrintSettings(copies: settings.copies, paper: settings.paper,
                              orientation: settings.orientation, pagesPerSheet: settings.pagesPerSheet)
        var pageCount = 0
        for selection in request.selections {
            try BatchValueAdmission.pages(selection.pageIDs)
            guard selection.pageIDs.count <= PrintLayout.maximumPages - pageCount else {
                throw OperationError(code: .resourceLimit)
            }
            pageCount += selection.pageIDs.count
        }

        // Authorize the complete job before asking for any page content.
        var snapshots: [ReaderPresentationSnapshot] = []
        for selection in request.selections {
            let current = try await authorizedSession(selection.source)
            let snapshot = try await readPresentation(selection.source)
            try snapshot.validate()
            guard snapshot.sessionID == selection.source.sessionID,
                  snapshot.revisionID == selection.source.revisionID, snapshot.readOnlyData.isEmpty else {
                throw OperationError(code: .verificationFailed)
            }
            try Self.match(snapshot, current: current)
            guard Set(selection.pageIDs).isSubset(of: Set(snapshot.pageManifest.pageIDs)) else {
                throw OperationError(code: .revisionConflict)
            }
            snapshots.append(snapshot)
        }

        let layout = PrintLayout(settings: settings)
        let pixelLimit = min(ReaderRenderRequest.maximumPixels, PrintLayout.maximumRasterBytes / 4 / pageCount)
        var pages: [PrintSheetView.Page] = []
        for (selection, snapshot) in zip(request.selections, snapshots) {
            let byID = Dictionary(uniqueKeysWithValues: snapshot.pages.map { ($0.pageID, $0) })
            for id in selection.pageIDs {
                try Task.checkCancellation()
                guard let page = byID[id] else { throw OperationError(code: .revisionConflict) }
                try Self.match(snapshot, current: try await authorizedSession(selection.source))
                let size = try layout.fittedSize(for: page.geometry)
                let viewport = try layout.viewport(pageID: id, size: size, pixelLimit: pixelLimit)
                let raster = try await render(selection.source, viewport)
                try Task.checkCancellation()
                try raster.validate(snapshot: snapshot, viewport: viewport)
                guard raster.result.ordinal == page.ordinal, raster.result.geometry == page.geometry,
                      raster.result.pixelFormat == .premultipliedRGBA8, raster.result.visibleText == nil,
                      let provider = CGDataProvider(data: raster.rgba as CFData),
                      let image = CGImage(width: viewport.pixelWidth, height: viewport.pixelHeight,
                          bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: viewport.bytesPerRow,
                          space: CGColorSpaceCreateDeviceRGB(),
                          bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Big.rawValue |
                              CGImageAlphaInfo.premultipliedLast.rawValue),
                          provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
                    throw OperationError(code: .verificationFailed)
                }
                pages.append(.init(source: selection.source, pageID: id, ordinal: page.ordinal, size: size, image: image))
            }
        }
        return PrintSheetView(request: request, layout: layout, snapshots: snapshots, pages: pages)
    }

    private func revalidate(_ view: PrintSheetView) async throws {
        for snapshot in view.snapshots {
            let source = OperationSourceBinding(sessionID: snapshot.sessionID, revisionID: snapshot.revisionID)
            try Self.match(snapshot, current: try await authorizedSession(source))
        }
    }

    private func authorizedSession(_ source: OperationSourceBinding) async throws -> DocumentSession {
        try Task.checkCancellation()
        let current = try await readSession(source.sessionID)
        guard current.sessionID == source.sessionID, current.currentRevisionID == source.revisionID else {
            throw OperationError(code: .revisionConflict)
        }
        guard current.recoveryState != .required else { throw OperationError(code: .recoveryRequired) }
        guard current.lockState == .unlocked else { throw OperationError(code: .passwordRequired) }
        try current.permissionSnapshot.authorize(.print)
        // The existing reader raster route admits only credential-free, unencrypted PDFs.
        guard !current.permissionSnapshot.encrypted else { throw OperationError(code: .unsupportedContent) }
        return current
    }

    private static func match(_ snapshot: ReaderPresentationSnapshot, current: DocumentSession) throws {
        guard let revision = current.revisions.first(where: { $0.revisionID == snapshot.revisionID }),
              revision.verificationState == .verified, revision.contentHash == snapshot.contentHash,
              revision.pageManifest == snapshot.pageManifest, current.pageIDs == snapshot.pageManifest.pageIDs,
              current.permissionSnapshot == snapshot.permissions else {
            throw OperationError(code: .revisionConflict)
        }
    }
}
