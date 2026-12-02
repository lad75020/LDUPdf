import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// SOURCE ONLY: signed production-callsite expectations. A refusal is never a
/// passing positive fidelity test. Every SDK object stays on the test native lane.
@MainActor final class ReaderBookmarkVerifierQualificationTests: XCTestCase {
    func testT030SignedFitImportNavigationUnrelatedRenameSaveCopyAndReopenPreserveSemantics() async throws {
        let fixtures = try await fixture()
        let bytes = T030FitLiteral.pdf()
        let input = fixtures.url("fit-original.pdf"), output = fixtures.url("fit-saved-new-copy.pdf")
        try await T030FitLiteral.write(bytes, to: input)
        let root = fixtures.url("fit-store"), client = DocumentWorkerClient()
        let store = SessionStore(rootURL: root)
        let reader = try ReaderDocumentService(store: store, workspaceURL: root, client: client)
        addTeardownBlock { try await reader.finish() }
        let session = try await reader.open(.init(id: UUID(), selectedURL: input, role: .sourceRead))
        let revision = try XCTUnwrap(session.currentRevisionID)
        let bookmarks = try await reader.bookmarks(session: session.sessionID, revision: revision)
        XCTAssertEqual(bookmarks.map(\.title), ["Fit retained", "XYZ edited"])
        let fit = try XCTUnwrap(bookmarks.first), xyz = try XCTUnwrap(bookmarks.last)
        XCTAssertEqual(fit.anchor.pageID, session.pageIDs[1])
        // Uses today's anchor API to require an actual admitted fit destination
        // rather than a fabricated XYZ point. No future symbol.
        let encoded = try JSONEncoder().encode(fit.anchor)
        let anchor = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNil(anchor["point"], "Fit carries no invented point coordinates")
        XCTAssertNotEqual(fit.anchor, ReaderAnchor(pageID: fit.anchor.pageID, point: .init(x: 0, y: 0)))
        XCTAssertEqual(try WorkerTransportCodec.decode(ReaderAnchor.self, encoded), fit.anchor)
        let before = try await reader.presentationSnapshot(session: session.sessionID, revision: revision)
        XCTAssertEqual(before.readOnlyData, bytes)
        // The combined Fit/bordered-Link source must actually render, too.
        // Passing import alone cannot qualify the representative 073/074 profile.
        let tile = try await reader.renderPage(session: session.sessionID, revision: revision,
            viewport: .init(pageID: session.pageIDs[0], pixelWidth: 300, pixelHeight: 400))
        let borderPixel = 280 * 1200 + 61 * 4
        XCTAssertEqual(Array(tile.rgba[borderPixel..<borderPixel + 4]), [255, 0, 0, 255])
        @MainActor func query(_ command: ReaderCommand, _ current: DocumentSession) async throws -> ReaderQueryResult {
            try await reader.query(OperationRequest(operationID: UUID(), sessionID: current.sessionID,
                expectedRevisionID: XCTUnwrap(current.currentRevisionID), command: .reader(command: command), idempotencyKey: UUID()))
        }
        _ = try await query(.view(state: .init(display: .continuous, zoom: 2, fit: .width, appearance: .dark)), session)
        let navigation = try await query(.navigateBookmark(id: fit.id), session)
        XCTAssertEqual(navigation.anchor, fit.anchor)
        XCTAssertEqual(navigation.view.fit, .page)
        XCTAssertEqual(navigation.view.display, .continuous); XCTAssertEqual(navigation.view.appearance, .dark)
        let readOnly = try await store.snapshot(sessionID: session.sessionID)
        XCTAssertEqual(readOnly, session)
        let afterNavigation = try await reader.presentationSnapshot(session: session.sessionID, revision: revision)
        XCTAssertEqual(afterNavigation.readOnlyData, bytes)
        XCTAssertEqual(afterNavigation.contentHash, before.contentHash)

        let renamed = try await reader.bookmark(OperationRequest(operationID: UUID(), sessionID: session.sessionID,
            expectedRevisionID: revision, command: .reader(command: .renameBookmark(id: xyz.id, title: "XYZ renamed")),
            idempotencyKey: UUID()))
        let renamedRevision = try XCTUnwrap(renamed.currentRevisionID)
        let retained = try await reader.bookmarks(session: session.sessionID, revision: renamedRevision)
        XCTAssertEqual(retained.first, fit)
        let edited = try await reader.presentationSnapshot(session: session.sessionID, revision: renamedRevision)
        let audits = try await readerVerifierIO { try [bytes, edited.readOnlyData].map(T030FitLiteral.audit) }
        XCTAssertEqual(audits[0].pages, audits[1].pages)
        XCTAssertEqual(audits[0].producer, audits[1].producer)
        XCTAssertEqual(audits[0].outlines[0], audits[1].outlines[0])
        XCTAssertEqual(audits[1].outlines.map(\.mode), ["Fit", "XYZ"])
        XCTAssertEqual(audits[1].outlines.map(\.ordinal), [1, 0])
        XCTAssertEqual(audits[1].outlines[0].parameters, [])
        XCTAssertEqual(audits[1].outlines[1].parameters, [20, 100])
        XCTAssertEqual(audits[1].outlines[1].title, "XYZ renamed")
        _ = try await reader.saveCopy(session: session.sessionID, revision: renamedRevision,
            selection: .init(id: UUID(), selectedURL: output, role: .outputWrite), operationID: UUID())
        let saved = try await fixtures.read("fit-saved-new-copy.pdf")
        XCTAssertEqual(saved, edited.readOnlyData)
        try await reader.close(session: session.sessionID, operationID: UUID())
        let reopened = try await reader.open(.init(id: UUID(), selectedURL: output, role: .sourceRead))
        let reimported = try await reader.bookmarks(session: reopened.sessionID, revision: XCTUnwrap(reopened.currentRevisionID))
        XCTAssertEqual(reimported.map(\.title), ["Fit retained", "XYZ renamed"])
        let reopenedFit = try XCTUnwrap(reimported.first)
        XCTAssertEqual(reopenedFit.anchor.pageID, reopened.pageIDs[1])
        _ = try await query(.view(state: .init(display: .singlePage, zoom: 3, fit: .width, appearance: .light)), reopened)
        let returned = try await query(.navigateBookmark(id: reopenedFit.id), reopened)
        XCTAssertEqual(returned.anchor, reopenedFit.anchor); XCTAssertEqual(returned.view.fit, .page)
        let savedAudit = try await readerVerifierIO { try T030FitLiteral.audit(saved) }
        XCTAssertEqual(savedAudit, audits[1])
        let original = try await fixtures.read("fit-original.pdf")
        XCTAssertEqual(original, bytes)
        XCTAssertNil(reader.publicationRequiringInspection)
    }

    func testT030SignedLocalGoToFitPreservesContainerOnUnrelatedRename() async throws {
        let fixtures = try await fixture()
        let source = T030FitLiteral.pdf(destination: "/A << /S /GoTo /D [4 0 R /Fit] >>")
        let manifest = PageManifest(pageIDs: (0..<2).map { _ in PageID(rawValue: UUID()) })
        let known = try await inspect(source, manifest, [], fixtures)
        let selected = try XCTUnwrap(known.last)
        let product = try await mutate(source, manifest, known, .renameBookmark(id: selected.id, title: "XYZ renamed"), fixtures)
        let audits = try await readerVerifierIO { try [source, product.bytes].map(T030FitLiteral.audit) }
        XCTAssertEqual(audits[0].outlines[0], audits[1].outlines[0])
        XCTAssertEqual(audits[1].outlines[0].container, "A.GoTo")
        XCTAssertEqual(audits[1].outlines[0].mode, "Fit")
        XCTAssertEqual(audits[0].pages, audits[1].pages); XCTAssertEqual(audits[0].producer, audits[1].producer)
        let reopened = try await inspect(product.bytes, manifest, product.bookmarks, fixtures)
        XCTAssertEqual(reopened, product.bookmarks)
    }

    func testT030SignedFitMalformedOtherModesAndRemoteTargetsRefuseInspection() async throws {
        let fixtures = try await fixture()
        let manifest = PageManifest(pageIDs: (0..<2).map { _ in PageID(rawValue: UUID()) })
        // Same literal source succeeds first; negatives differ only in destination.
        let admitted = try await inspect(T030FitLiteral.pdf(), manifest, [], fixtures)
        XCTAssertEqual(admitted.map(\.title), ["Fit retained", "XYZ edited"])
        for destination in ["/Dest [4 0 R /Fit 0]", "/Dest [4 0 R /Fit null]",
            "/Dest [4 0 R /FitH 100]", "/Dest [4 0 R /FitV 20]", "/Dest [4 0 R /FitB]",
            "/Dest [4 0 R /FitR 0 0 100 100]", "/Dest [4 0 R /Unknown]", "/Dest [4 0 R (Fit)]",
            "/Dest [99 0 R /Fit]", "/Dest [7 0 R /Fit]", "/Dest [1 /Fit]",
            "/Dest (named-destination)", "/A << /S /GoToR /F (never-open.pdf) /D [0 /Fit] >>",
            "/A << /S /GoTo /D [4 0 R /Fit] /Next << /S /URI /URI (https://example.invalid) >> >>",
            "/Dest [4 0 R /Fit] /A << /S /GoTo /D [4 0 R /Fit] >>"] {
            let source = T030FitLiteral.pdf(destination: destination)
            let files = try await ReaderVerifierFiles.make(source, manifest, .describe, [], fixtures.root, phase: .readerInspect)
            let client = DocumentWorkerClient()
            do {
                let reply = try await client.execute(files.request, credential: nil, sources: [files.source], stages: [])
                try reply.validate(for: files.request)
                XCTAssertEqual(reply.error?.code, .unsupportedContent)
                XCTAssertNil(reply.readerBookmarks); XCTAssertNil(reply.readerDescription); XCTAssertNil(reply.stage)
                let readback = try await files.read()
                XCTAssertEqual(readback.source, source); XCTAssertTrue(readback.stage.isEmpty)
            } catch { client.close(); try? await files.close(); throw error }
            client.close(); try await files.close()
        }
    }

    #if DEBUG
    func testT030SignedFitDestinationOutlineAndBorderLossesRefuseAfterRealPositive() async throws {
        let fixtures = try await fixture()
        let source = T030FitLiteral.pdf()
        let manifest = PageManifest(pageIDs: (0..<2).map { _ in PageID(rawValue: UUID()) })
        let known = try await inspect(source, manifest, [], fixtures)
        let selected = try XCTUnwrap(known.last)
        let command = ReaderCommand.renameBookmark(id: selected.id, title: "XYZ renamed")
        let positive = try await mutate(source, manifest, known, command, fixtures)
        let audits = try await readerVerifierIO { try [source, positive.bytes].map(T030FitLiteral.audit) }
        XCTAssertEqual(audits[0].outlines[0], audits[1].outlines[0]); XCTAssertEqual(audits[0].pages, audits[1].pages)
        // Existing signed-worker final-candidate failures: changedNumber converts
        // the first Fit destination to XYZ; missingKey drops that Fit outline;
        // loseLink removes the sole bordered Link. No success provider/hook added.
        for mode in [FoundationQualificationMode.changedNumber, .missingKey, .loseLink] {
            try await refuse(source, manifest, known, command, fixtures, mode: mode, expected: .fidelityRequiresReview)
        }
    }
    #endif

    func testSignedAddRenameRemoveAndIndependentReadbackRequireRealPDF() async throws {
        let fixtures = try await fixture()
        let bytes = try XCTUnwrap(fixtures.originals["a.pdf"])
        let manifest = PageManifest(pageIDs: (0..<3).map { _ in PageID(rawValue: UUID()) })
        let id = UUID(), anchor = ReaderAnchor(pageID: manifest.pageIDs[2], point: PDFPoint(x: 72, y: 700))
        let added = try await mutate(bytes, manifest, [], .addBookmark(id: id, title: "Return here", anchor: anchor), fixtures)
        XCTAssertEqual(added.bookmarks, [ReaderBookmark(id: id, title: "Return here", anchor: anchor)])
        let inspected = try await inspect(added.bytes, manifest, added.bookmarks, fixtures)
        XCTAssertEqual(inspected, added.bookmarks)
        let renamed = try await mutate(added.bytes, manifest, added.bookmarks,
            .renameBookmark(id: id, title: "Renamed"), fixtures)
        let removed = try await mutate(renamed.bytes, manifest, renamed.bookmarks, .removeBookmark(id: id), fixtures)
        XCTAssertTrue(removed.bookmarks.isEmpty)
        let audits = try await readerVerifierIO { try [bytes, added.bytes, renamed.bytes, removed.bytes].map { try ReaderVerifierAudit.read($0) } }
        for audit in audits.dropFirst() { XCTAssertEqual(audit.pages, audits[0].pages); XCTAssertEqual(audit.info, audits[0].info) }
        XCTAssertEqual(audits[1].outlines, [.init(title: "Return here", ordinal: 2, x: 72, y: 700, depth: 0)])
        XCTAssertEqual(audits[2].outlines, [.init(title: "Renamed", ordinal: 2, x: 72, y: 700, depth: 0)])
        XCTAssertTrue(audits[3].outlines.isEmpty)
    }



    func testSignedNestedSpliceAndConservedSiblingRequirePositiveFidelity() async throws {
        let fixtures = try await fixture()
        let bytes = try await readerVerifierIO { ReaderVerifierAudit.nestedPDF() }
        let manifest = PageManifest(pageIDs: (0..<2).map { _ in PageID(rawValue: UUID()) })
        let known = try await inspect(bytes, manifest, [], fixtures)
        XCTAssertEqual(known.map(\.title), ["Parent", "Child", "Sibling"])
        let selected = try XCTUnwrap(known.first)
        let renamed = try await mutate(bytes, manifest, known, .renameBookmark(id: selected.id, title: "Renamed"), fixtures)
        let removed = try await mutate(renamed.bytes, manifest, renamed.bookmarks, .removeBookmark(id: selected.id), fixtures)
        XCTAssertEqual(removed.bookmarks, Array(known.dropFirst()))
        let before = try await readerVerifierIO { try ReaderVerifierAudit.read(bytes) }
        let after = try await readerVerifierIO { try ReaderVerifierAudit.read(removed.bytes) }
        XCTAssertEqual(before.pages, after.pages); XCTAssertEqual(before.info, after.info)
        XCTAssertEqual(after.outlines, [.init(title: "Child", ordinal: 1, x: 40, y: 80, depth: 0),
            .init(title: "Sibling", ordinal: 0, x: 30, y: 70, depth: 0)])
        #if DEBUG
        // Paired same-source sibling-loss control, after a required real positive.
        try await refuse(bytes, manifest, known, .renameBookmark(id: selected.id, title: "Renamed"),
            fixtures, mode: .loseForm, expected: .fidelityRequiresReview)
        #endif
    }

    #if DEBUG
    func testSignedMetadataAnnotationContentAndOutlineTamperNeverStage() async throws {
        let fixtures = try await fixture()
        let bytes = try await readerVerifierIO { ReaderVerifierAudit.nestedPDF() }
        let manifest = PageManifest(pageIDs: (0..<2).map { _ in PageID(rawValue: UUID()) })
        // Use the rich PDF with its outline removed by fixture construction only.
        // This remains actual source input; the production path never repairs it.
        let source = try await readerVerifierIO { ReaderVerifierAudit.nestedPDF(includeOutlines: false) }
        let command = ReaderCommand.addBookmark(id: UUID(), title: "Bound",
            anchor: ReaderAnchor(pageID: manifest.pageIDs[1], point: PDFPoint(x: 40, y: 80)))
        _ = try await mutate(source, manifest, [], command, fixtures) // Cannot count refusals as a paired positive.
        for mode in [FoundationQualificationMode.loseMetadata, .loseLink, .changedStream,
                     .changedString, .changedNumber, .missingKey, .arrayOrder, .booleanNumber, .changedType] {
            try await refuse(source, manifest, [], command, fixtures, mode: mode, expected: .fidelityRequiresReview)
        }
    }

    func testSignedReadAcceptsMissingRootCountButNotIncorrectCountOrEdit() async throws {
        let fixtures = try await fixture()
        let manifest = PageManifest(pageIDs: (0..<2).map { _ in PageID(rawValue: UUID()) })
        let source = ReaderVerifierAudit.nestedPDF(rootCount: "")
        let known = try await inspect(source, manifest, [], fixtures)
        XCTAssertEqual(known.map(\.title), ["Parent", "Child", "Sibling"])
        let id = try XCTUnwrap(known.first?.id)
        try await refuse(source, manifest, known, .renameBookmark(id: id, title: "Refused"),
                         fixtures, expected: .unsupportedContent)
        for invalid in [ReaderVerifierAudit.nestedPDF(rootCount: " /Count 2"),
                        ReaderVerifierAudit.nestedPDF(cycle: true, rootCount: "")] {
            do {
                _ = try await inspect(invalid, manifest, [], fixtures)
                XCTFail("Expected invalid outline to be refused")
            } catch let error as OperationError {
                XCTAssertEqual(error.code, .unsupportedContent)
            }
        }
    }

    func testSignedMalformedAndRemoteOutlineRefusalsClearEveryResult() async throws {
        let fixtures = try await fixture()
        let manifest = PageManifest(pageIDs: (0..<2).map { _ in PageID(rawValue: UUID()) })
        let command = ReaderCommand.addBookmark(id: UUID(), title: "Refused",
            anchor: ReaderAnchor(pageID: manifest.pageIDs[0], point: PDFPoint(x: 20, y: 100)))
        let remote = try await readerVerifierIO { ReaderVerifierAudit.nestedPDF(remote: true) }
        let cycle = try await readerVerifierIO { ReaderVerifierAudit.nestedPDF(cycle: true) }
        let oversized = try await readerVerifierIO { ReaderVerifierAudit.nestedPDF(oversizedTitle: true) }
        try await refuse(remote, manifest, [], command, fixtures, expected: .unsupportedContent)
        try await refuse(cycle, manifest, [], command, fixtures, expected: .unsupportedContent)
        try await refuse(oversized, manifest, [], command, fixtures, expected: .resourceLimit)
    }

    func testSignedCancellationAfterActualBookmarkWriteRollsBackAndClearsResults() async throws {
        let fixtures = try await fixture()
        let bytes = try XCTUnwrap(fixtures.originals["a.pdf"])
        let manifest = PageManifest(pageIDs: (0..<3).map { _ in PageID(rawValue: UUID()) })
        let files = try await ReaderVerifierFiles.make(bytes, manifest,
            .addBookmark(id: UUID(), title: "Cancelled", anchor: ReaderAnchor(pageID: manifest.pageIDs[0], point: PDFPoint(x: 72, y: 700))), [], fixtures.root)
        let client = DocumentWorkerClient()
        do {
            client.armFoundationForQualification(.afterWrite)
            let work = Task { try await client.execute(files.request, credential: nil, sources: [files.source], stages: [files.stage]) }
            let held = try await checkpoint(client, files.request.transport.operation.operationID)
            XCTAssertTrue(held.nativeEntered); XCTAssertTrue(held.nativeBalanced); XCTAssertTrue(held.wrote)
            XCTAssertFalse(held.cleanupComplete); XCTAssertFalse(client.foundationDrained)
            let partial = try await files.read(); XCTAssertFalse(partial.stage.isEmpty)
            _ = try await client.controlFoundationForQualification(files.request.transport.operation.operationID, action: "cancel")
            let reply = try await work.value
            XCTAssertEqual(reply.error?.code, .cancelled)
            XCTAssertNil(reply.stage); XCTAssertNil(reply.readerBookmarks); XCTAssertNil(reply.readerQuery); XCTAssertNil(reply.readerDescription)
            let cleanup = try XCTUnwrap(reply.cleanup); try cleanup.validate(for: files.request)
            let final = try await files.read(); XCTAssertTrue(final.stage.isEmpty); XCTAssertEqual(final.source, bytes)
            let observation = try XCTUnwrap(client.lastFoundationObservationForQualification)
            XCTAssertEqual(observation.rollbackAttempts, 1); XCTAssertEqual(observation.closePasses, 1)
            XCTAssertEqual(observation.closedHandles, 2); XCTAssertTrue(observation.cleanupComplete)
            XCTAssertTrue(client.foundationDrained)
        } catch {
            _ = try? await client.controlFoundationForQualification(files.request.transport.operation.operationID, action: "cancel")
            client.close(); try? await files.close(); throw error
        }
        client.close(); try await files.close()
    }

    private func checkpoint(_ client: DocumentWorkerClient, _ id: UUID) async throws -> FoundationQualificationObservation {
        for _ in 0..<240 {
            do {
                if let value = try await client.controlFoundationForQualification(id, action: "observe"), value.phase == .writeHeld { return value }
            } catch let error as OperationError { if error.code != .resourceLimit { throw error } }
            try await Task.sleep(for: .milliseconds(20))
        }
        _ = try? await client.controlFoundationForQualification(id, action: "cancel")
        throw OperationError(code: .verificationFailed)
    }
    private func refuse(_ bytes: Data, _ manifest: PageManifest, _ known: [ReaderBookmark], _ command: ReaderCommand,
        _ fixtures: ReaderOwnedFixtures, mode: FoundationQualificationMode? = nil, expected: OperationErrorCode) async throws {
        let files = try await ReaderVerifierFiles.make(bytes, manifest, command, known, fixtures.root)
        let client = DocumentWorkerClient()
        do {
            if let mode { client.armFoundationForQualification(mode) }
            let reply = try await client.execute(files.request, credential: nil, sources: [files.source], stages: [files.stage])
            XCTAssertEqual(reply.error?.code, expected)
            XCTAssertNil(reply.stage); XCTAssertNil(reply.readerBookmarks); XCTAssertNil(reply.readerQuery); XCTAssertNil(reply.readerDescription)
            let cleanup = try XCTUnwrap(reply.cleanup); try cleanup.validate(for: files.request)
            let result = try await files.read(); XCTAssertTrue(result.stage.isEmpty); XCTAssertEqual(result.source, bytes)
            XCTAssertTrue(client.foundationDrained)
        } catch { client.close(); try? await files.close(); throw error }
        client.close(); try await files.close()
    }
    #endif

    private func fixture() async throws -> ReaderOwnedFixtures {
        let fixtures = try await ReaderOwnedFixtures.make()
        addTeardownBlock { try await fixtures.finish() }
        return fixtures
    }
    private func mutate(_ bytes: Data, _ manifest: PageManifest, _ known: [ReaderBookmark],
        _ command: ReaderCommand, _ fixtures: ReaderOwnedFixtures) async throws -> ReaderVerifierProduct {
        let files = try await ReaderVerifierFiles.make(bytes, manifest, command, known, fixtures.root)
        let client = DocumentWorkerClient()
        do {
            let reply = try await client.execute(files.request, credential: nil, sources: [files.source], stages: [files.stage])
            XCTAssertNil(reply.error, "A refusal does not qualify a positive bookmark stage")
            let receipt = try XCTUnwrap(reply.stage), bookmarks = try XCTUnwrap(reply.readerBookmarks)
            let result = try await files.read()
            XCTAssertFalse(result.stage.isEmpty); XCTAssertNotEqual(result.stage, bytes)
            XCTAssertTrue(result.stage.starts(with: Data("%PDF-".utf8)))
            XCTAssertEqual(receipt.byteCount, Int64(result.stage.count)); XCTAssertEqual(receipt.contentHash, readerVerifierHash(result.stage))
            XCTAssertEqual(result.source, bytes); XCTAssertTrue(client.foundationDrained)
            let cleanup = try XCTUnwrap(reply.cleanup); try cleanup.validate(for: files.request)
            client.close(); try await files.close()
            return ReaderVerifierProduct(bytes: result.stage, bookmarks: bookmarks)
        } catch { client.close(); try? await files.close(); throw error }
    }
    private func inspect(_ bytes: Data, _ manifest: PageManifest, _ known: [ReaderBookmark],
        _ fixtures: ReaderOwnedFixtures) async throws -> [ReaderBookmark] {
        let files = try await ReaderVerifierFiles.make(bytes, manifest, .describe, known, fixtures.root, phase: .readerInspect)
        let client = DocumentWorkerClient()
        do {
            let reply = try await client.execute(files.request, credential: nil, sources: [files.source], stages: [])
            if let error = reply.error { throw error }
            XCTAssertNil(reply.stage)
            let bookmarks = try XCTUnwrap(reply.readerBookmarks)
            let result = try await files.read(); XCTAssertTrue(result.stage.isEmpty); XCTAssertEqual(result.source, bytes)
            XCTAssertTrue(client.foundationDrained)
            client.close(); try await files.close()
            return bookmarks
        } catch { client.close(); try? await files.close(); throw error }
    }
}

/// Source literals and independent CG readback only; no producer inspection or
/// serialization creates the expected Fit/XYZ semantics or border conservation.
private nonisolated enum T030FitLiteral {
    struct Outline: Equatable, Sendable {
        let title: String, ordinal: Int, mode: String, parameters: [Double], container: String
    }
    struct Page: Equatable, Sendable {
        let media: CGRect, crop: CGRect, rotation: Int32, content: Data
        let border: [Double], color: [Double], rect: [Double], uri: String
    }
    struct Audit: Equatable, Sendable { let outlines: [Outline], pages: [Page]; let producer: String }
    @concurrent static func write(_ bytes: Data, to url: URL) async throws {
        try bytes.write(to: url, options: .withoutOverwriting)
    }
    static func pdf(destination: String = "/Dest [4 0 R /Fit]") -> Data {
        let ink = "0 0 1 rg 10 10 20 20 re f\n"
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R /Outlines 5 0 R >>",
            "<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Resources << >> /Contents 9 0 R /Annots [10 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [10 20 410 320] /CropBox [30 40 390 300] /Rotate 90 /Resources << >> /Contents 9 0 R >>",
            "<< /Type /Outlines /First 6 0 R /Last 7 0 R /Count 2 >>",
            "<< /Title (Fit retained) /Parent 5 0 R /Next 7 0 R \(destination) >>",
            "<< /Title (XYZ edited) /Parent 5 0 R /Prev 6 0 R /Dest [3 0 R /XYZ 20 100 null] >>",
            "<< /Producer (Independent T030 literal) >>",
            "<< /Length \(ink.utf8.count) >>\nstream\n\(ink)endstream",
            "<< /Type /Annot /Subtype /Link /P 3 0 R /Rect [60 80 120 140] /Border [0 0 4] /C [1 0 0] /A << /S /URI /URI (https://example.invalid/fit-never-dispatched) >> >>"
        ]
        var bytes = Data("%PDF-1.7\n".utf8), offsets = [0]
        for (index, object) in objects.enumerated() {
            offsets.append(bytes.count); bytes.append(Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8))
        }
        let xref = bytes.count
        bytes.append(Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8))
        for offset in offsets.dropFirst() { bytes.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        bytes.append(Data("trailer\n<< /Size \(objects.count + 1) /Root 1 0 R /Info 8 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return bytes
    }
    static func audit(_ bytes: Data) throws -> Audit {
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        let document = try XCTUnwrap(CGPDFDocument(provider))
        let catalog = try XCTUnwrap(document.catalog)
        var root: CGPDFDictionaryRef?, node: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(catalog, "Outlines", &root), let root,
              CGPDFDictionaryGetDictionary(root, "First", &node) else { throw OperationError(code: .verificationFailed) }
        var outlines: [Outline] = [], seen: [CGPDFDictionaryRef] = []
        while let current = node {
            guard outlines.count < 10, !seen.contains(current) else { throw OperationError(code: .verificationFailed) }
            seen.append(current)
            var dest: CGPDFArrayRef?, title: CGPDFStringRef?, page: CGPDFDictionaryRef?, mode: UnsafePointer<CChar>?
            var container = "Dest"
            if !CGPDFDictionaryGetArray(current, "Dest", &dest) {
                var action: CGPDFDictionaryRef?, kind: UnsafePointer<CChar>?
                guard CGPDFDictionaryGetDictionary(current, "A", &action), let action,
                      CGPDFDictionaryGetName(action, "S", &kind), let kind, String(cString: kind) == "GoTo",
                      CGPDFDictionaryGetArray(action, "D", &dest) else { throw OperationError(code: .verificationFailed) }
                container = "A.GoTo"
            }
            guard let dest,
                  CGPDFDictionaryGetString(current, "Title", &title), let title,
                  let text = CGPDFStringCopyTextString(title), CGPDFArrayGetDictionary(dest, 0, &page), let page,
                  let ordinal = (0..<document.numberOfPages).first(where: { document.page(at: $0 + 1)?.dictionary == page }),
                  CGPDFArrayGetName(dest, 1, &mode), let mode else { throw OperationError(code: .verificationFailed) }
            let name = String(cString: mode)
            var parameters: [Double] = []
            if name == "Fit" {
                guard CGPDFArrayGetCount(dest) == 2 else { throw OperationError(code: .verificationFailed) }
            } else {
                guard name == "XYZ", CGPDFArrayGetCount(dest) == 5 else { throw OperationError(code: .verificationFailed) }
                for index in 2...3 {
                    var number: CGPDFReal = 0
                    guard CGPDFArrayGetNumber(dest, index, &number) else { throw OperationError(code: .verificationFailed) }
                    parameters.append(Double(number))
                }
                var zoom: CGPDFObjectRef?
                guard CGPDFArrayGetObject(dest, 4, &zoom), let zoom, CGPDFObjectGetType(zoom) == .null else {
                    throw OperationError(code: .verificationFailed)
                }
            }
            outlines.append(.init(title: text as String, ordinal: ordinal, mode: name, parameters: parameters, container: container))
            node = nil; _ = CGPDFDictionaryGetDictionary(current, "Next", &node)
        }
        guard outlines.count == 2, document.numberOfPages == 2 else { throw OperationError(code: .verificationFailed) }
        var pages: [Page] = []
        for ordinal in 0..<document.numberOfPages {
            let page = try XCTUnwrap(document.page(at: ordinal + 1)), dictionary = try XCTUnwrap(page.dictionary)
            var stream: CGPDFStreamRef?
            guard CGPDFDictionaryGetStream(dictionary, "Contents", &stream), let stream else { throw OperationError(code: .verificationFailed) }
            var format = CGPDFDataFormat.raw
            let content = try XCTUnwrap(CGPDFStreamCopyData(stream, &format)) as Data
            XCTAssertEqual(format, .raw)
            var border: [Double] = [], color: [Double] = [], rect: [Double] = [], uri = "", annotations: CGPDFArrayRef?
            if CGPDFDictionaryGetArray(dictionary, "Annots", &annotations), let annotations {
                XCTAssertEqual(CGPDFArrayGetCount(annotations), 1)
                var link: CGPDFDictionaryRef?, action: CGPDFDictionaryRef?, text: CGPDFStringRef?
                guard CGPDFArrayGetDictionary(annotations, 0, &link), let link,
                      CGPDFDictionaryGetDictionary(link, "A", &action), let action,
                      CGPDFDictionaryGetString(action, "URI", &text), let text,
                      let value = CGPDFStringCopyTextString(text) else { throw OperationError(code: .verificationFailed) }
                uri = value as String
                border = try numbers(link, "Border"); color = try numbers(link, "C"); rect = try numbers(link, "Rect")
            }
            pages.append(.init(media: page.getBoxRect(.mediaBox), crop: page.getBoxRect(.cropBox),
                rotation: page.rotationAngle, content: content, border: border, color: color, rect: rect, uri: uri))
        }
        let info = try XCTUnwrap(document.info)
        var producer: CGPDFStringRef?
        guard CGPDFDictionaryGetString(info, "Producer", &producer), let producer,
              let text = CGPDFStringCopyTextString(producer) else { throw OperationError(code: .verificationFailed) }
        return Audit(outlines: outlines, pages: pages, producer: text as String)
    }
    private static func numbers(_ dictionary: CGPDFDictionaryRef, _ key: String) throws -> [Double] {
        var array: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(dictionary, key, &array), let array else { throw OperationError(code: .verificationFailed) }
        return try (0..<CGPDFArrayGetCount(array)).map { index in
            var number: CGPDFReal = 0
            guard CGPDFArrayGetNumber(array, index, &number) else { throw OperationError(code: .verificationFailed) }
            return Double(number)
        }
    }
}

private nonisolated struct ReaderVerifierProduct: Sendable { let bytes: Data; let bookmarks: [ReaderBookmark] }
private nonisolated func readerVerifierHash(_ bytes: Data) -> String {
    SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
}
/// Synthetic fixture/file/readback work uses the existing test native queue.
/// This is not a worker producer and creates no second execution policy.
private nonisolated func readerVerifierIO<T: Sendable>(
    _ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        NativeExecutionLane.queue.async {
            do { continuation.resume(returning: try autoreleasepool(invoking: work)) }
            catch { continuation.resume(throwing: error) }
        }
    }
}

private nonisolated struct ReaderVerifierFiles: Sendable {
    let root: URL, source: FileHandle, stage: FileHandle
    let request: FoundationStageRequest
    static func make(_ bytes: Data, _ manifest: PageManifest, _ command: ReaderCommand, _ known: [ReaderBookmark],
        _ parent: URL, phase: FoundationStagePhase = .readerBookmark) async throws -> Self {
        try await readerVerifierIO {
            let root = parent.appendingPathComponent("bookmark-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            var sourceFD: Int32 = -1, stageFD: Int32 = -1
            do {
                let input = root.appendingPathComponent("source.pdf"), output = root.appendingPathComponent("private.pdf")
                try bytes.write(to: input, options: .withoutOverwriting)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: input.path)
                sourceFD = Darwin.open(input.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
                stageFD = Darwin.open(output.path, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
                guard sourceFD >= 0, stageFD >= 0 else { throw OperationError(code: .verificationFailed) }
                let hash = readerVerifierHash(bytes)
                let session = SessionID(rawValue: UUID()), revision = RevisionID(rawValue: UUID())
                let operation = OperationRequest(operationID: UUID(), sessionID: session, expectedRevisionID: revision,
                    command: .reader(command: command), idempotencyKey: UUID())
                let source = WorkerSourceDescriptor(operationID: operation.operationID, sessionID: session,
                    revision: RevisionBinding(revisionID: revision, contentHash: hash),
                    identity: SourceIdentity(resourceIdentifier: try identity(sourceFD), contentHash: hash), byteCount: Int64(bytes.count))
                let transport = WorkerTransportRequest(schemaVersion: 1, operation: operation, sources: [source],
                    stage: WorkerStageDescriptor(stageID: UUID(), resourceIdentifier: try identity(stageFD),
                        byteLimit: WorkerTransportCodec.maximumStageBytes))
                return Self(root: root, source: FileHandle(fileDescriptor: sourceFD, closeOnDealloc: false),
                    stage: FileHandle(fileDescriptor: stageFD, closeOnDealloc: false),
                    request: FoundationStageRequest(transport: transport, manifest: manifest, phase: phase, readerBookmarks: known))
            } catch {
                if sourceFD >= 0 { _ = Darwin.close(sourceFD) }; if stageFD >= 0 { _ = Darwin.close(stageFD) }
                try? FileManager.default.removeItem(at: root)
                throw error
            }
        }
    }
    private static func identity(_ fd: Int32) throws -> Data {
        var value = stat()
        guard fstat(fd, &value) == 0 else { throw OperationError(code: .verificationFailed) }
        return Data([UInt64(UInt32(bitPattern: value.st_dev)), UInt64(value.st_ino)].flatMap { number in
            (0..<8).reversed().map { UInt8(truncatingIfNeeded: number >> ($0 * 8)) }
        })
    }
    func read() async throws -> (source: Data, stage: Data) {
        try await readerVerifierIO { (try Self.read(source), try Self.read(stage)) }
    }
    private static func read(_ handle: FileHandle) throws -> Data {
        var value = stat()
        guard fstat(handle.fileDescriptor, &value) == 0, value.st_size >= 0,
              value.st_size <= WorkerTransportCodec.maximumStageBytes else { throw OperationError(code: .verificationFailed) }
        var bytes = Data(count: Int(value.st_size))
        let count = bytes.withUnsafeMutableBytes { pread(handle.fileDescriptor, $0.baseAddress, $0.count, 0) }
        guard count == bytes.count else { throw OperationError(code: .verificationFailed) }
        return bytes
    }
    func close() async throws {
        try await readerVerifierIO {
            defer { try? FileManager.default.removeItem(at: root) }
            defer { try? stage.close() }
            try source.close()
        }
    }
}

/// Independent CG object readback plus PDFKit text checks. It never calls the
/// producer's inspect or parses a typed reply as evidence that PDF bytes changed.
private nonisolated enum ReaderVerifierAudit {
    struct Outline: Equatable, Sendable { let title: String; let ordinal: Int; let x: Double; let y: Double; let depth: Int }
    struct Page: Equatable, Sendable {
        let media: CGRect, crop: CGRect
        let rotation: Int32
        let text: String
        let content: [Data]
        let annotationContents: [String]
    }
    struct Audit: Sendable { let pages: [Page]; let info: [String: String]; let outlines: [Outline] }
    static func read(_ bytes: Data) throws -> Audit {
        guard let provider = CGDataProvider(data: bytes as CFData), let cg = CGPDFDocument(provider),
              let catalog = cg.catalog, let native = PDFDocument(data: bytes), !native.isLocked,
              cg.numberOfPages == native.pageCount else { throw OperationError(code: .verificationFailed) }
        var pages: [Page] = []
        for index in 0..<cg.numberOfPages {
            guard let page = cg.page(at: index + 1), let pageDictionary = page.dictionary,
                  let text = native.page(at: index)?.string else { throw OperationError(code: .verificationFailed) }
            var streams: [Data] = [], content: CGPDFObjectRef?
            if CGPDFDictionaryGetObject(pageDictionary, "Contents", &content), let content {
                if CGPDFObjectGetType(content) == .stream {
                    var stream: CGPDFStreamRef?
                    guard CGPDFObjectGetValue(content, .stream, &stream), let stream else { throw OperationError(code: .verificationFailed) }
                    streams.append(try decoded(stream))
                } else {
                    var array: CGPDFArrayRef?
                    guard CGPDFObjectGetValue(content, .array, &array), let array else { throw OperationError(code: .verificationFailed) }
                    for offset in 0..<CGPDFArrayGetCount(array) {
                        var stream: CGPDFStreamRef?
                        guard CGPDFArrayGetStream(array, offset, &stream), let stream else { throw OperationError(code: .verificationFailed) }
                        streams.append(try decoded(stream))
                    }
                }
            }
            var annotations: CGPDFArrayRef?, contents: [String] = []
            if CGPDFDictionaryGetArray(pageDictionary, "Annots", &annotations), let annotations {
                for offset in 0..<CGPDFArrayGetCount(annotations) {
                    var annotation: CGPDFDictionaryRef?
                    guard CGPDFArrayGetDictionary(annotations, offset, &annotation), let annotation else { throw OperationError(code: .verificationFailed) }
                    contents.append(try string(annotation, "Contents"))
                }
            }
            pages.append(Page(media: page.getBoxRect(.mediaBox), crop: page.getBoxRect(.cropBox), rotation: page.rotationAngle,
                text: text, content: streams, annotationContents: contents))
        }
        var info: [String: String] = [:]
        if let dictionary = cg.info {
            for key in ["Title", "Author", "Subject"] {
                var value: CGPDFStringRef?
                if CGPDFDictionaryGetString(dictionary, key, &value), let value,
                   let text = CGPDFStringCopyTextString(value) { info[key] = text as String }
            }
        }
        var root: CGPDFDictionaryRef?, outlines: [Outline] = []
        if CGPDFDictionaryGetDictionary(catalog, "Outlines", &root), let root {
            var seen: [CGPDFDictionaryRef] = []
            try walk(root, depth: 0, cg: cg, result: &outlines, seen: &seen)
        }
        return Audit(pages: pages, info: info, outlines: outlines)
    }
    private static func walk(_ parent: CGPDFDictionaryRef, depth: Int, cg: CGPDFDocument,
        result: inout [Outline], seen: inout [CGPDFDictionaryRef]) throws {
        guard depth <= 32 else { throw OperationError(code: .verificationFailed) }
        var child: CGPDFDictionaryRef?
        _ = CGPDFDictionaryGetDictionary(parent, "First", &child)
        while let node = child {
            guard result.count < 1024, !seen.contains(where: { $0 == node }) else { throw OperationError(code: .verificationFailed) }
            seen.append(node)
            var destination: CGPDFArrayRef?, action: CGPDFDictionaryRef?
            if !CGPDFDictionaryGetArray(node, "Dest", &destination) {
                guard CGPDFDictionaryGetDictionary(node, "A", &action), let action,
                      CGPDFDictionaryGetArray(action, "D", &destination) else { throw OperationError(code: .verificationFailed) }
            }
            guard let destination, CGPDFArrayGetCount(destination) == 5 else { throw OperationError(code: .verificationFailed) }
            var page: CGPDFDictionaryRef?, mode: UnsafePointer<CChar>?, x: CGPDFReal = 0, y: CGPDFReal = 0
            guard CGPDFArrayGetDictionary(destination, 0, &page), let page,
                  CGPDFArrayGetName(destination, 1, &mode), let mode, String(cString: mode) == "XYZ",
                  CGPDFArrayGetNumber(destination, 2, &x), CGPDFArrayGetNumber(destination, 3, &y),
                  let ordinal = (0..<cg.numberOfPages).first(where: { cg.page(at: $0 + 1)?.dictionary == page }) else {
                throw OperationError(code: .verificationFailed)
            }
            result.append(Outline(title: try string(node, "Title"), ordinal: ordinal, x: Double(x), y: Double(y), depth: depth))
            try walk(node, depth: depth + 1, cg: cg, result: &result, seen: &seen)
            child = nil; _ = CGPDFDictionaryGetDictionary(node, "Next", &child)
        }
    }
    private static func decoded(_ stream: CGPDFStreamRef) throws -> Data {
        var format = CGPDFDataFormat.raw
        guard let bytes = CGPDFStreamCopyData(stream, &format), format == .raw else { throw OperationError(code: .verificationFailed) }
        return bytes as Data
    }
    private static func string(_ dictionary: CGPDFDictionaryRef, _ key: String) throws -> String {
        var value: CGPDFStringRef?
        guard CGPDFDictionaryGetString(dictionary, key, &value), let value,
              let text = CGPDFStringCopyTextString(value) else { throw OperationError(code: .verificationFailed) }
        return text as String
    }
    static func nestedPDF(remote: Bool = false, cycle: Bool = false, oversizedTitle: Bool = false,
                          includeOutlines: Bool = true, rootCount: String = " /Count 3") -> Data {
        let first = "BT /F1 14 Tf 20 120 Td (nested first) Tj ET\n"
        let second = "BT /F1 14 Tf 20 120 Td (nested second) Tj ET\n"
        let destination = remote ? "/A << /S /URI /URI (https://example.invalid/never-open) >>" : "/Dest [3 0 R /XYZ 20 100 null]"
        let parentTitle = oversizedTitle ? String(repeating: "A", count: 4_097) : "Parent"
        let childNext = cycle ? " /Next 11 0 R" : ""
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R\(includeOutlines ? " /Outlines 9 0 R" : "") >>",
            "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Resources << /Font << /F1 7 0 R >> >> /Contents 5 0 R /Annots [13 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Rotate 90 /Resources << /Font << /F1 7 0 R >> >> /Contents 6 0 R >>",
            "<< /Length \(first.utf8.count) >>\nstream\n\(first)endstream",
            "<< /Length \(second.utf8.count) >>\nstream\n\(second)endstream",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
            "<< /Title (Bookmark fixture) /Author (Synthetic) /Subject (Preserve) >>",
            "<< /Type /Outlines /First 10 0 R /Last 12 0 R\(rootCount) >>",
            "<< /Title (\(parentTitle)) /Parent 9 0 R /First 11 0 R /Last 11 0 R /Next 12 0 R /Count 1 \(destination) >>",
            "<< /Title (Child) /Parent 10 0 R\(childNext) /Dest [4 0 R /XYZ 40 80 null] >>",
            "<< /Title (Sibling) /F 2 /C [0.2 0.4 0.6] /FixturePrivate << /Value (retain me) >> /Parent 9 0 R /Prev 10 0 R /Dest [3 0 R /XYZ 30 70 null] >>",
            "<< /Type /Annot /Subtype /Text /Rect [10 10 30 30] /Contents (kept annotation) /Name /Note >>"
        ]
        var bytes = Data("%PDF-1.7\n".utf8), offsets = [0]
        for (index, object) in objects.enumerated() {
            offsets.append(bytes.count); bytes.append(Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8))
        }
        let xref = bytes.count
        bytes.append(Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8))
        for offset in offsets.dropFirst() { bytes.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        bytes.append(Data("trailer\n<< /Size \(objects.count + 1) /Root 1 0 R /Info 8 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return bytes
    }
}
