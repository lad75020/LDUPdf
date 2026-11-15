import Foundation

/// Ephemeral display values only. No URL, descriptor, credential or SDK handle.
nonisolated struct ReaderPresentationPage: Sendable, Equatable {
    let pageID: PageID
    let ordinal: Int
    let geometry: PageGeometry
}

nonisolated enum ReaderPresentationPhase: String, Sendable {
    case privateReadHash, decode, layout, pageDraw, firstReadable, renderCompletion
}

/// Durations are observations, never performance budgets or acceptance receipts.
/// The main-actor flag describes the instrumented isolation; thread is observed.
nonisolated struct ReaderPresentationMeasurement: Sendable {
    let phase: ReaderPresentationPhase
    let duration: Duration
    let onMainActor: Bool
    let onMainThread: Bool
}

nonisolated struct ReaderPresentationSnapshot: Sendable {
    let sessionID: SessionID
    let revisionID: RevisionID
    let contentHash: String
    let pageManifest: PageManifest
    let pages: [ReaderPresentationPage]
    let permissions: PermissionSnapshot
    let readOnlyData: Data
    let measurements: [ReaderPresentationMeasurement]

    func validate() throws {
        _ = try pageManifest.validated()
        guard !pages.isEmpty, pages.count == pageManifest.pageIDs.count,
              contentHash.utf8.count == 64 else { throw OperationError(code: .verificationFailed) }
        guard !permissions.locked else { throw OperationError(code: .passwordRequired) }
        // Credential-free display is deliberately bounded to ordinary PDFs.
        guard !permissions.encrypted else { throw OperationError(code: .unsupportedContent) }
        for (index, page) in pages.enumerated() {
            guard page.ordinal == index, page.pageID == pageManifest.pageIDs[index],
                  try page.geometry.validated() == page.geometry else { throw OperationError(code: .verificationFailed) }
        }
    }
}

/// Trusted raw raster plus the exact worker binding. No compressed image/PDF
/// decoding, path, FD or native PDF owner reaches the presentation layer.
nonisolated struct ReaderRenderPage: Sendable {
    let result: ReaderRenderResult
    let rgba: Data
    let measurements: [ReaderPresentationMeasurement]
    func validate(snapshot: ReaderPresentationSnapshot, viewport: ReaderRenderRequest) throws {
        try viewport.validate()
        let r = result
        guard r.request == viewport, r.sessionID == snapshot.sessionID,
              r.revision.revisionID == snapshot.revisionID, r.revision.contentHash == snapshot.contentHash,
              snapshot.pageManifest.pageIDs.indices.contains(r.ordinal),
              snapshot.pageManifest.pageIDs[r.ordinal] == viewport.pageID,
              r.bytesPerRow == viewport.bytesPerRow, rgba.count == viewport.byteCount,
              try r.geometry.validated() == r.geometry,
              r.visibleText == nil || (viewport.includeText && (try? snapshot.permissions.authorize(.copy)) != nil) else {
            throw OperationError(code: .verificationFailed)
        }
    }
}
