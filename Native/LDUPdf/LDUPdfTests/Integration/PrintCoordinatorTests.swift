import AppKit
import CoreGraphics
import Foundation
import XCTest
@testable import LDUPdf

@MainActor final class PrintCoordinatorTests: XCTestCase {
    func testHostedOrderedSnapshotsShareNativePreviewAndSpoolLayout() async throws {
        let fixture = try await T028TileFixture.make(profile: .contentOnly)
        addTeardownBlock { try await fixture.finish() }
        let second = try await fixture.reader.open(.init(id: UUID(), selectedURL: fixture.files.url("a.pdf"), role: .sourceRead))
        let firstBinding = try binding(fixture.session)
        let secondBinding = try binding(second)
        let expectedIDs = [fixture.session.pageIDs[2], fixture.session.pageIDs[0], second.pageIDs[0]]
        let settings = try PrintSettings(copies: 3, paper: .letter, orientation: .landscape, pagesPerSheet: .two)
        let request = try PrintRequest(selections: [
            .init(source: firstBinding, pageIDs: Array(expectedIDs.prefix(2))),
            .init(source: secondBinding, pageIDs: [expectedIDs[2]])
        ], settings: settings)

        var approvedView: PrintSheetView?
        var handoffs = 0
        let application = ReaderApplicationState(service: fixture.reader)
        let coordinator = PrintCoordinator(service: fixture.reader, application: application, review: { view in
            XCTAssertFalse(application.beginCommand(), "Other reader commands are excluded during preview")
            approvedView = view
            XCTAssertEqual(view.request.settings, settings)
            XCTAssertEqual(view.pages.map(\.source), [firstBinding, firstBinding, secondBinding])
            XCTAssertEqual(view.pages.map(\.pageID), expectedIDs)
            XCTAssertEqual(view.pages.map(\.ordinal), [2, 0, 0])
            XCTAssertTrue(view.snapshots.allSatisfy { $0.readOnlyData.isEmpty })
            XCTAssertEqual(view.layout.paper, NSSize(width: 792, height: 612))
            XCTAssertEqual(view.layout.columns, 2)
            XCTAssertEqual(view.layout.rows, 1)
            var range = NSRange()
            XCTAssertTrue(view.knowsPageRange(&range))
            XCTAssertEqual(range, NSRange(location: 1, length: 2))
            XCTAssertEqual(view.rectForPage(1), NSRect(x: 36, y: 660, width: 720, height: 540))
            XCTAssertEqual(view.rectForPage(2), NSRect(x: 36, y: 36, width: 720, height: 540))
            XCTAssertEqual(view.rectForPage(3), .zero)
            try self.assertFirstSheetDrawsBothPages(view)
            return true
        }, confirm: { view in
            XCTAssertFalse(application.beginCommand(), "Other reader commands are excluded during approval")
            XCTAssertTrue(view === approvedView)
            return {
                XCTAssertFalse(application.beginCommand(), "Admission is held through native handoff")
                handoffs += 1
                return .init(accepted: true, cancelled: false)
            }
        })
        let outcome = try await coordinator.print(request) {}
        guard case .accepted(_, false) = outcome else { return XCTFail("Expected acceptance from the test handoff") }
        XCTAssertEqual(handoffs, 1)
        XCTAssertFalse(application.admission.isBusy, "The completed attempt releases admission")
        let unchanged = try await fixture.files.read("tiles.pdf")
        XCTAssertEqual(unchanged, fixture.bytes)
    }

    func testHostedCloseAfterNativeApprovalInvalidatesConsent() async throws {
        let fixture = try await T028TileFixture.make(profile: .contentOnly)
        addTeardownBlock { try await fixture.finish() }
        let source = try binding(fixture.session)
        let request = try PrintRequest(selections: [.init(source: source, pageIDs: [fixture.session.pageIDs[0]])],
            settings: .init(copies: 1, paper: .a4, orientation: .portrait, pagesPerSheet: .one))
        let coordinator = PrintCoordinator(service: fixture.reader, review: { _ in true }, confirm: { _ in
            try await fixture.reader.close(session: source.sessionID, operationID: UUID())
            return {
                XCTFail("Closed session reached native submission")
                return .init(accepted: true, cancelled: false)
            }
        })
        do {
            _ = try await coordinator.print(request) {}
            XCTFail("Expected stale approval to be refused")
        } catch let error as OperationError {
            XCTAssertEqual(error.code, .revisionConflict)
        }
    }

    func testPermissionDenialAndRevocationAreCheckedBeforeHandoff() async throws {
        let fixture = try PrintFixture()
        for deniedInitially in [true, false] {
            var denied = deniedInitially
            var renders = 0
            let coordinator = fixture.coordinator(
                current: { fixture.session(canPrint: !denied) },
                raster: { viewport in renders += 1; return fixture.raster(viewport) },
                review: { _ in XCTAssertFalse(deniedInitially); return true },
                confirm: { _ in
                    denied = true
                    return {
                        XCTFail("Revoked permission reached submission")
                        return .init(accepted: true, cancelled: false)
                    }
                })
            do {
                _ = try await coordinator.print(fixture.request) {}
                XCTFail("Expected print permission denial")
            } catch let error as OperationError {
                XCTAssertEqual(error.code, .permissionDenied)
            }
            XCTAssertEqual(renders, deniedInitially ? 0 : 1)
        }
    }

    func testRasterWithDifferentRevisionHashNeverReachesPreview() async throws {
        let fixture = try PrintFixture()
        let coordinator = fixture.coordinator(
            raster: { fixture.raster($0, hash: String(repeating: "b", count: 64)) },
            review: { _ in XCTFail("Unbound raster reached preview"); return false },
            confirm: { _ in XCTFail("Unbound raster reached printer choice"); return nil })
        do {
            _ = try await coordinator.print(fixture.request) {}
            XCTFail("Expected provenance refusal")
        } catch let error as OperationError {
            XCTAssertEqual(error.code, .verificationFailed)
        }
    }

    func testChangedIntentAfterApprovalRequiresFreshPreviewAndApproval() async throws {
        let fixture = try PrintFixture()
        var generation = 0
        var previews = 0
        var handoffs = 0
        let coordinator = fixture.coordinator(review: { _ in previews += 1; return true }, confirm: { _ in
            if previews == 1 { generation += 1 }
            return { handoffs += 1; return .init(accepted: true, cancelled: false) }
        })
        func check(_ expected: Int) throws {
            guard generation == expected else { throw OperationError(code: .revisionConflict) }
        }
        do {
            _ = try await coordinator.print(fixture.request) { try check(0) }
            XCTFail("Expected changed intent to invalidate approval")
        } catch let error as OperationError {
            XCTAssertEqual(error.code, .revisionConflict)
        }
        XCTAssertEqual(handoffs, 0)
        let outcome = try await coordinator.print(fixture.request) { try check(1) }
        guard case .accepted(_, false) = outcome else { return XCTFail("Expected new approval to reach the fake handoff") }
        XCTAssertEqual(previews, 2)
        XCTAssertEqual(handoffs, 1)
    }

    func testNativePanelCancelAndTaskCancellationAfterApprovalPreventHandoff() async throws {
        let fixture = try PrintFixture()
        let panelCancelled = fixture.coordinator(confirm: { _ in nil })
        let panelOutcome = try await panelCancelled.print(fixture.request) {}
        XCTAssertEqual(panelOutcome, .cancelledBeforeHandoff)

        let taskCancelled = fixture.coordinator(confirm: { _ in
            withUnsafeCurrentTask { $0?.cancel() }
            return {
                XCTFail("Cancelled task reached submission")
                return .init(accepted: true, cancelled: false)
            }
        })
        let task = Task { @MainActor in try await taskCancelled.print(fixture.request) {} }
        let taskOutcome = try await task.value
        XCTAssertEqual(taskOutcome, .cancelledBeforeHandoff)
    }

    func testLateCancellationPreservesAcceptanceAndAmbiguousFailureStaysUnconfirmed() async throws {
        let fixture = try PrintFixture()
        for accepted in [true, false] {
            for cancelAfterHandoff in [true, false] {
                let coordinator = fixture.coordinator(confirm: { _ in
                    {
                        if cancelAfterHandoff { withUnsafeCurrentTask { $0?.cancel() } }
                        return .init(accepted: accepted, cancelled: false)
                    }
                })
                let task = Task { @MainActor in try await coordinator.print(fixture.request) {} }
                let outcome = try await task.value
                if accepted {
                    guard case .accepted(_, let cancellationRequested) = outcome else {
                        XCTFail("Expected native acceptance to survive task cancellation")
                        continue
                    }
                    XCTAssertEqual(cancellationRequested, cancelAfterHandoff)
                } else {
                    XCTAssertEqual(outcome, .unconfirmedAfterHandoff(cancellationRequested: cancelAfterHandoff))
                }
            }
        }
        let nativeCancelled = fixture.coordinator(confirm: { _ in
            { .init(accepted: false, cancelled: true) }
        })
        let outcome = try await nativeCancelled.print(fixture.request) {}
        XCTAssertEqual(outcome, .unconfirmedAfterHandoff(cancellationRequested: true))
    }

    func testSupportedNUpGridsKeepSlotsInsideOrientedPaper() throws {
        let geometry = try PrintFixture().geometry
        let grids: [(PrintSettings.PagesPerSheet, Int, Int)] = [
            (.one, 1, 1), (.two, 1, 2), (.four, 2, 2), (.six, 2, 3), (.nine, 3, 3), (.sixteen, 4, 4)
        ]
        for (nUp, columns, rows) in grids {
            for orientation in [PrintSettings.Orientation.portrait, .landscape] {
                let settings = try PrintSettings(copies: 2, paper: .legal, orientation: orientation, pagesPerSheet: nUp)
                let layout = PrintLayout(settings: settings)
                let portrait = orientation == .portrait
                XCTAssertEqual(layout.paper, portrait ? NSSize(width: 612, height: 1008) : NSSize(width: 1008, height: 612))
                XCTAssertEqual(layout.columns, portrait ? columns : rows)
                XCTAssertEqual(layout.rows, portrait ? rows : columns)
                XCTAssertEqual(layout.pagesPerSheet, nUp.rawValue)
                let size = try layout.fittedSize(for: geometry)
                var occupied: [NSRect] = []
                for slot in 0..<nUp.rawValue {
                    let rect = layout.rect(for: size, slot: slot)
                    XCTAssertTrue(layout.content.contains(rect))
                    XCTAssertFalse(occupied.contains { $0.intersects(rect) })
                    occupied.append(rect)
                }
            }
        }
    }

    private func binding(_ session: DocumentSession) throws -> OperationSourceBinding {
        try .init(sessionID: session.sessionID, revisionID: XCTUnwrap(session.currentRevisionID))
    }

    private func assertFirstSheetDrawsBothPages(_ view: PrintSheetView) throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 792, height: 612, bitsPerComponent: 8,
            bytesPerRow: 792 * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
        let frame = view.sheetRect(1)
        context.translateBy(x: 0, y: -frame.minY)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        view.draw(frame)
        let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        func isWhite(_ x: Int, _ y: Int) -> Bool {
            let offset = (y * 792 + x) * 4
            return bytes[offset] == 255 && bytes[offset + 1] == 255 && bytes[offset + 2] == 255 && bytes[offset + 3] == 255
        }
        // Columns are inside distinct slots. The margin and gutter stay white.
        XCTAssertFalse(isWhite(150, 200))
        XCTAssertFalse(isWhite(630, 200))
        XCTAssertTrue(isWhite(12, 200))
        XCTAssertTrue(isWhite(396, 200))
    }
}

@MainActor private struct PrintFixture {
    let source = OperationSourceBinding(sessionID: .init(rawValue: UUID()), revisionID: .init(rawValue: UUID()))
    let pageID = PageID(rawValue: UUID())
    let hash = String(repeating: "a", count: 64)
    let request: PrintRequest
    let geometry: PageGeometry

    init() throws {
        let box = PDFRect(x: 0, y: 0, width: 300, height: 400)
        geometry = PageGeometry(mediaBox: box, cropBox: box, rotationDegrees: 0)
        request = try PrintRequest(selections: [.init(source: source, pageIDs: [pageID])],
            settings: .init(copies: 1, paper: .a4, orientation: .portrait, pagesPerSheet: .one))
    }

    func session(canPrint: Bool = true) -> DocumentSession {
        let manifest = PageManifest(pageIDs: [pageID])
        let revision = DocumentRevision(schemaVersion: 1, revisionID: source.revisionID,
            parentRevisionID: nil, contentHash: hash, privateRelativePath: .init(rawValue: "committed.pdf"),
            byteCount: 12, pageManifest: manifest, createdAt: Date(), triggeringOperationID: UUID(), verificationState: .verified)
        return DocumentSession(schemaVersion: 1, sessionID: source.sessionID, sourceState: .newBlank,
            sourceGrantID: nil, sourceIdentity: nil, importedRevisionID: nil, currentRevisionID: source.revisionID,
            savedOutputRevisionID: nil, revisions: [revision], pageIDs: [pageID], titleForUI: "Print fixture",
            dirty: false, lockState: .unlocked, permissionSnapshot: .init(encrypted: false, locked: false,
                authenticatedRole: .none, canCopy: false, canEdit: false, canAnnotate: false, canFill: false,
                canSign: false, canPrint: canPrint), recoveryState: .none)
    }

    func raster(_ viewport: ReaderRenderRequest, hash override: String? = nil) -> ReaderRenderPage {
        XCTAssertFalse(viewport.includeText)
        return ReaderRenderPage(result: .init(request: viewport, sessionID: source.sessionID,
            revision: .init(revisionID: source.revisionID, contentHash: override ?? hash), ordinal: 0,
            geometry: geometry, visibleText: nil, workerSeconds: 0, workerOnMainThread: false),
            rgba: Data(repeating: 255, count: viewport.byteCount), measurements: [])
    }

    func coordinator(current: (@MainActor () throws -> DocumentSession)? = nil,
                     raster: (@MainActor (ReaderRenderRequest) throws -> ReaderRenderPage)? = nil,
                     review: @escaping PrintCoordinator.Review = { _ in true },
                     confirm: @escaping PrintCoordinator.Confirm) -> PrintCoordinator {
        PrintCoordinator(readSession: { _ in try current?() ?? session() },
            readPresentation: { _ in
                .init(sessionID: source.sessionID, revisionID: source.revisionID, contentHash: hash,
                      pageManifest: .init(pageIDs: [pageID]), pages: [.init(pageID: pageID, ordinal: 0, geometry: geometry)],
                      permissions: session().permissionSnapshot, readOnlyData: Data(), measurements: [])
            }, render: { _, viewport in try raster?(viewport) ?? self.raster(viewport) },
            review: review, confirm: confirm)
    }
}
