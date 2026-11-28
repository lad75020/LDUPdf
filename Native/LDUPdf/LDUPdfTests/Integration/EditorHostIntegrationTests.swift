import CoreGraphics
import Darwin
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// Actual T037 app-host entry -> existing scheduler/store -> normal signed
/// worker. No qualification selector, successful executor, output gate waiver or
/// publisher substitute. Source prepared only; parent owns native execution.
@MainActor final class EditorHostIntegrationTests: XCTestCase {
    func testExplicitInstalledTrueTypePreviewAcceptanceCommitsActualOutput() async throws {
        let (files, service, original) = try await host()
        let selected = try await hit(service, original)
        let font = try await Task.detached {
            try T033FontResource(referenceID: UUID(), bytes: Data(contentsOf: URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Andale Mono.ttf")))
        }.value
        let resource = EditorResource(binding: .init(sessionID: original.sessionID, revisionID: original.currentRevisionID!),
            purpose: .font, payload: .font(font), displayName: "AndaleMono")
        let proposed = EditorCommand(request: try command(original, .changeText(token: selected.token, text: "replaced editing phrase")),
            options: .text(options: try .init(font: font, frame: .init(x: 72, y: 640, width: 300, height: 90)), resource: resource))
        guard case .preview(let preview) = try await call(service, original, .preview(proposed)) else { return XCTFail("Actual selected font preview required") }
        guard case .preview(let repeated) = try await call(service, original, .preview(proposed)) else { return XCTFail("Repeated actual selected font preview required") }
        XCTAssertEqual(repeated, preview, "Same source/command/font/frame must produce the exact same preview")
        guard case .committed(let edited, _) = try await call(service, original, .apply(try proposed.acceptingPreview(preview.digest), consent: nil)) else {
            return XCTFail("Actual accepted real-font edit must commit")
        }
        XCTAssertNotEqual(edited.currentRevisionID, original.currentRevisionID)
        let display = try await service.presentationSnapshot(session: edited.sessionID, revision: XCTUnwrap(edited.currentRevisionID))
        try T033Fixtures.checkInstalledTrueType(display.readOnlyData, original: files.bytes,
            font: font.bytes, text: "replaced editing phrase")
        let destination = try fixturePhysical(files.root).appendingPathComponent("T037-real-font-new-copy.pdf")
        let saved = try await service.saveCopy(session: edited.sessionID, revision: XCTUnwrap(edited.currentRevisionID),
            selection: .init(id: UUID(), selectedURL: destination, role: .outputWrite), operationID: UUID())
        XCTAssertFalse(saved.dirty)
        let reopened = try await Task.detached { try Data(contentsOf: destination) }.value
        XCTAssertEqual(reopened, display.readOnlyData)
        try T033Fixtures.checkInstalledTrueType(reopened, original: files.bytes, font: font.bytes, text: "replaced editing phrase")
        await refuses(.nameCollision) { _ = try await service.saveCopy(session: saved.sessionID, revision: XCTUnwrap(saved.currentRevisionID),
            selection: .init(id: UUID(), selectedURL: destination, role: .outputWrite), operationID: UUID()) }
        XCTAssertEqual(try Data(contentsOf: destination), reopened)
        XCTAssertEqual(try Data(contentsOf: files.root.appendingPathComponent("original.pdf")), files.bytes)
    }
    // Review corrections: authored before the corresponding production fixes.
    func testMetadataTitleOnlyPreservesUncheckedPopulatedAbsentAndEmptyFieldsInNewCopy() async throws {
        for info in ["<< /Title (old) /Author (author) /Subject (subject) /Keywords (alpha, beta; gamma) >>",
                     "<< /Title (old) >>", "<< /Title (old) /Author () /Subject () /Keywords () >>"] {
            let (root, service, original) = try await importedHost(T036Fixtures.pdf(info: info))
            guard case .metadata(let before) = try await call(service, original, .metadata) else { return XCTFail("Fresh source metadata required") }
            let reader = ReaderDocumentState(snapshot: original, service: service)
            await reader.loadPresentation(); reader.editor.show(.metadata)
            // Deliberately do not load the inspector. Submission must read fresh bytes.
            reader.editor.draft.changeTitle = true; reader.editor.draft.title = "changed title"
            reader.editor.draft.author = "unchecked stale draft must not win"
            reader.editor.draft.subject = "unchecked stale draft must not win"
            reader.editor.draft.keywords = "unchecked, stale, draft"
            await reader.editor.submit(reader: reader)
            XCTAssertNil(reader.editor.errorMessage)
            let edited = reader.model.snapshot
            XCTAssertNotEqual(edited.currentRevisionID, original.currentRevisionID)
            let expected = MetadataFieldsValue(title: "changed title", author: before.author, subject: before.subject, keywords: before.keywords)
            guard case .metadata(let actual) = try await call(service, edited, .metadata) else { return XCTFail("Actual committed metadata required") }
            XCTAssertEqual(actual, expected)
            let url = root.appendingPathComponent("title-only-new-copy.pdf")
            _ = try await service.saveCopy(session: edited.sessionID, revision: XCTUnwrap(edited.currentRevisionID),
                selection: .init(id: UUID(), selectedURL: url, role: .outputWrite), operationID: UUID())
            let saved = try Data(contentsOf: url)
            let savedInfo = try T036Fixtures.info(saved)
            XCTAssertEqual(savedInfo["Title"], expected.title); XCTAssertEqual(savedInfo["Author"], expected.author)
            XCTAssertEqual(savedInfo["Subject"], expected.subject)
            XCTAssertEqual(savedInfo["Keywords"], expected.keywords.map { $0.joined(separator: ", ") })
            // Checked empty is an explicit present-empty value, including Keywords [].
            reader.editor.draft.title = ""; reader.editor.draft.changeKeywords = true; reader.editor.draft.keywords = ""
            await reader.editor.submit(reader: reader)
            XCTAssertNil(reader.editor.errorMessage)
            guard case .metadata(let empty) = try await call(service, reader.model.snapshot, .metadata) else { return XCTFail("Actual empty metadata required") }
            XCTAssertEqual(empty, .init(title: "", author: before.author, subject: before.subject, keywords: []))
            reader.cancelPresentation()
        }
    }

    func testBackgroundNormalModelAddChangeSaveUsesSelectedColorAndRangeAndRejectsExplicitPosition() async throws {
        let (root, service, original) = try await importedHost(T036Fixtures.pdf())
        let reader = ReaderDocumentState(snapshot: original, service: service)
        await reader.loadPresentation(); reader.editor.show(.presentation)
        reader.editor.draft.presentationKind = .background; reader.editor.draft.text = "old hidden text draft"
        reader.editor.draft.range = "2-3"; reader.editor.draft.red = 1
        reader.editor.draft.originX = 123; reader.editor.draft.originY = 234
        let add = try reader.editor.makeCommand(reader: reader)
        guard case .setPresentation(let spec) = add.command else { return XCTFail("Background spec required") }
        XCTAssertNil(spec.position); XCTAssertNil(spec.style); XCTAssertEqual(spec.value, "")
        await reader.editor.submit(reader: reader)
        XCTAssertNil(reader.editor.errorMessage)
        let first = reader.model.snapshot
        let known = try XCTUnwrap(reader.editor.knownPresentations(reader: reader).first)
        reader.editor.choosePresentation(known, reader: reader)
        reader.editor.draft.red = 0; reader.editor.draft.blue = 1
        await reader.editor.submit(reader: reader)
        XCTAssertNil(reader.editor.errorMessage)
        let edited = reader.model.snapshot
        XCTAssertNotEqual(first.currentRevisionID, edited.currentRevisionID)
        let url = root.appendingPathComponent("background-new-copy.pdf")
        _ = try await service.saveCopy(session: edited.sessionID, revision: XCTUnwrap(edited.currentRevisionID),
            selection: .init(id: UUID(), selectedURL: url, role: .outputWrite), operationID: UUID())
        let saved = try Data(contentsOf: url), before = try T036Fixtures.audit(T036Fixtures.pdf()), after = try T036Fixtures.audit(saved)
        XCTAssertEqual(after.pixels[0], before.pixels[0])
        for index in [1, 2] {
            XCTAssertNotEqual(after.pixels[index], before.pixels[index])
            let tile = try await service.renderPage(session: edited.sessionID, revision: XCTUnwrap(edited.currentRevisionID),
                viewport: .init(pageID: edited.pageIDs[index], pixelWidth: 300, pixelHeight: 400))
            XCTAssertEqual(Array(tile.rgba[0..<4]), [0, 0, 255, 255], "Actual selected background color")
        }
        let invalid = PresentationSpecValue(elementID: UUID(), kind: .background, pageIDs: [edited.pageIDs[0]], value: "", style: nil,
            color: spec.color, opacity: 1, position: .init(x: 20, y: 20), batesPrefix: nil, batesSuffix: nil, batesStart: nil, batesPadding: nil)
        let forbidden = EditorCommand(request: try command(edited, .setPresentation(spec: invalid)), options: .presentation(try .init()))
        await refuses(.unsupportedContent) { _ = try await self.call(service, edited, .apply(forbidden, consent: nil)) }
        let unchanged = try await service.snapshot(session: edited.sessionID); XCTAssertEqual(unchanged.currentRevisionID, edited.currentRevisionID)
        // Imported previous-intent construction must omit position too, without guessing kind.
        reader.observedPage(edited.pageIDs[0]); reader.editor.hitKind = .presentation
        await reader.editor.hit(reader: reader, point: .init(x: 40, y: 35))
        let imported = try XCTUnwrap(reader.editor.importedPresentations.first)
        reader.editor.chooseImportedPresentation(imported, reader: reader)
        reader.editor.draft.presentationKind = .background; reader.editor.draft.text = "old imported text draft"
        reader.editor.draft.action = .remove
        let remove = try reader.editor.makeCommand(reader: reader)
        guard case .presentation(let options) = remove.options else { return XCTFail("Imported intent required") }
        XCTAssertEqual(options.previous?.spec.kind, .background); XCTAssertNil(options.previous?.spec.position)
        XCTAssertEqual(options.previous?.spec.value, "")
        reader.cancelPresentation()
    }

    func testTaggedWatermarkSurvivesEachBookmarkCommitWithRevisionBindingUndoRedoEditAndRemove() async throws {
        let (_, service, original) = try await importedHost(T036Fixtures.pdf())
        let reader = ReaderDocumentState(snapshot: original, service: service)
        await reader.loadPresentation(); reader.editor.show(.presentation)
        reader.editor.draft.text = "LOCAL_TAG"; reader.editor.draft.originX = 72; reader.editor.draft.originY = 200
        await reader.editor.submit(reader: reader)
        XCTAssertNil(reader.editor.errorMessage)
        let id = try XCTUnwrap(reader.editor.knownPresentations(reader: reader).first?.spec.elementID)
        var revisions = [try XCTUnwrap(reader.model.snapshot.currentRevisionID)]
        var bookmarkID: UUID?
        for action in 0..<3 {
            let staleKnown = try XCTUnwrap(reader.editor.knownPresentations(reader: reader).first)
            if action == 0 { await reader.commitBookmark(title: "bookmark"); bookmarkID = reader.selectedBookmarkID }
            else if action == 1 { await reader.commitBookmark(title: "renamed", renaming: try XCTUnwrap(bookmarkID)) }
            else { reader.selectedBookmarkID = bookmarkID; await reader.removeSelectedBookmark() }
            XCTAssertNil(reader.errorMessage)
            let current = try XCTUnwrap(reader.model.snapshot.currentRevisionID)
            XCTAssertNotEqual(current, revisions.last); revisions.append(current)
            reader.editor.choosePresentation(staleKnown, reader: reader)
            XCTAssertNil(reader.editor.selectedPresentationID, "A pre-bookmark row cannot select the new revision")
            let known = try XCTUnwrap(reader.editor.knownPresentations(reader: reader).first)
            XCTAssertEqual(known.binding, .init(sessionID: original.sessionID, revisionID: current)); XCTAssertEqual(known.spec.elementID, id)
            reader.editor.choosePresentation(known, reader: reader)
            reader.editor.draft.text = "LOCAL_TAG_\(action)"
            await reader.editor.submit(reader: reader)
            XCTAssertNil(reader.editor.errorMessage)
            let display = try await service.presentationSnapshot(session: original.sessionID, revision: XCTUnwrap(reader.model.snapshot.currentRevisionID))
            XCTAssertTrue(PDFDocument(data: display.readOnlyData)?.page(at: 0)?.string?.contains("LOCAL_TAG_\(action)") == true)
            // Undo the presentation change, then bookmark; both local mappings remain bound.
            await reader.moveHistory(redo: false); XCTAssertEqual(reader.model.snapshot.currentRevisionID, current)
            XCTAssertEqual(reader.editor.knownPresentations(reader: reader).first?.binding.revisionID, current)
            await reader.moveHistory(redo: false); XCTAssertEqual(reader.model.snapshot.currentRevisionID, revisions[revisions.count - 2])
            XCTAssertEqual(reader.editor.knownPresentations(reader: reader).first?.binding.revisionID, reader.model.snapshot.currentRevisionID)
            await reader.moveHistory(redo: true); await reader.moveHistory(redo: true)
            revisions[revisions.count - 1] = try XCTUnwrap(reader.model.snapshot.currentRevisionID)
        }
        // A different reader/session has no local ownership even when opened from tagged bytes.
        let final = reader.model.snapshot
        let unobservedReader = ReaderDocumentState(snapshot: final, service: service)
        XCTAssertTrue(unobservedReader.editor.knownPresentations(reader: unobservedReader).isEmpty)
        let display = try await service.presentationSnapshot(session: final.sessionID, revision: XCTUnwrap(final.currentRevisionID))
        let (_, otherService, other) = try await importedHost(display.readOnlyData)
        let otherReader = ReaderDocumentState(snapshot: other, service: otherService)
        XCTAssertTrue(reader.editor.knownPresentations(reader: otherReader).isEmpty)
        // Unobserved content mutations must not acquire this local map.
        let metadata = EditorCommand(request: try command(final, .setMetadata(fields: .init(title: "external route", author: nil, subject: nil, keywords: nil))), options: .presentation(try .init()))
        guard case .committed(let external, _) = try await call(service, final, .apply(metadata, consent: nil)) else { return XCTFail("Actual external route commit required") }
        try await reader.model.refresh(); await reader.loadPresentation()
        XCTAssertEqual(reader.model.snapshot.currentRevisionID, external.currentRevisionID)
        XCTAssertTrue(reader.editor.knownPresentations(reader: reader).isEmpty)
        // Return through verified history; normal remove uses the original tag ID.
        try await reader.model.undo(); await reader.loadPresentation()
        let known = try XCTUnwrap(reader.editor.knownPresentations(reader: reader).first)
        reader.editor.choosePresentation(known, reader: reader); reader.editor.draft.action = .remove
        await reader.editor.submit(reader: reader); XCTAssertNil(reader.editor.errorMessage)
        XCTAssertTrue(reader.editor.knownPresentations(reader: reader).isEmpty)
        let removed = try await service.presentationSnapshot(session: final.sessionID, revision: XCTUnwrap(reader.model.snapshot.currentRevisionID))
        XCTAssertFalse(PDFDocument(data: removed.readOnlyData)?.page(at: 0)?.string?.contains("LOCAL_TAG") == true)
        reader.cancelPresentation()
    }

    #if DEBUG
    func testHeldActualPreviewRefusesPageDraftResourceAndDisplayInvalidationButAcceptsUnchanged() async throws {
        for change in ["page", "draft", "resource", "display", "unchanged"] {
            let (_, service, original) = try await host()
            let reader = ReaderDocumentState(snapshot: original, service: service)
            await reader.loadPresentation(); reader.editor.show()
            await reader.editor.hit(reader: reader, point: .init(x: 80, y: 704))
            let font = try T033Fixtures.font()
            let resource = EditorResource(binding: .init(sessionID: original.sessionID, revisionID: original.currentRevisionID!),
                purpose: .font, payload: .font(font), displayName: "T033Synthetic")
            reader.editor.receive(resource, reader: reader)
            reader.editor.draft.text = "NEW_T033"; reader.editor.draft.x = 72; reader.editor.draft.y = 640
            reader.editor.draft.width = 300; reader.editor.draft.height = 90
            let submittedBefore = try service.client.qualificationSnapshot().submittedJobs
            var observedActualReply = false
            // Existing owned callback barrier: the signed worker has produced
            // the actual page-1 response, but the host has not received it yet.
            // Invalidate while owning that callback, then release EXACT bytes.
            // This is not a fabricated success or a transform of worker values.
            service.client.alterNextFoundationReplyForQualification { bytes in
                let packet = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
                XCTAssertNil(packet["error"])
                XCTAssertNotNil((packet["textEditing"] as? [String: Any])?["preview"])
                XCTAssertTrue(reader.editor.busy); XCTAssertNil(reader.editor.preview)
                observedActualReply = true
                if change == "page" { reader.observedPage(original.pageIDs[1]) }
                if change == "draft" { reader.editor.draft.text = "NEWER_DRAFT" }
                if change == "resource" { reader.editor.receive(resource, reader: reader) }
                if change == "display" { reader.cancelPresentation() }
                return bytes
            }
            await reader.editor.submit(reader: reader)
            XCTAssertTrue(observedActualReply)
            XCTAssertFalse(reader.editor.busy); XCTAssertTrue(service.client.foundationDrained)
            XCTAssertEqual(try service.client.qualificationSnapshot().submittedJobs, submittedBefore + 1)
            if change == "unchanged" {
                XCTAssertNotNil(reader.editor.preview)
                await reader.editor.acceptPreview(reader: reader); XCTAssertNil(reader.editor.errorMessage)
                XCTAssertNotEqual(reader.model.snapshot.currentRevisionID, original.currentRevisionID)
            } else {
                XCTAssertNil(reader.editor.preview); XCTAssertNil(reader.editor.pendingSignature)
                await reader.editor.acceptPreview(reader: reader); await reader.editor.acceptSignature(reader: reader)
                XCTAssertEqual(try service.client.qualificationSnapshot().submittedJobs, submittedBefore + 1,
                    "Stale response cannot issue any later prepare/apply worker request")
                let unchanged = try await service.snapshot(session: original.sessionID); XCTAssertEqual(unchanged, original)
            }
            reader.cancelPresentation(); try await service.finish()
        }
    }

    func testHeldActualPrepareRefusesPageChangeBeforeApplyContinuation() async throws {
        let (_, service, original) = try await host()
        let reader = ReaderDocumentState(snapshot: original, service: service)
        await reader.loadPresentation(); reader.editor.show()
        await reader.editor.hit(reader: reader, point: .init(x: 80, y: 704))
        let font = try T033Fixtures.font()
        reader.editor.receive(EditorResource(binding: .init(sessionID: original.sessionID, revisionID: original.currentRevisionID!),
            purpose: .font, payload: .font(font), displayName: "T033Synthetic"), reader: reader)
        reader.editor.draft.text = "NEW_T033"; reader.editor.draft.x = 72; reader.editor.draft.y = 640
        reader.editor.draft.width = 300; reader.editor.draft.height = 90
        await reader.editor.submit(reader: reader)
        let preview = try XCTUnwrap(reader.editor.preview)
        // Host scheduler ticket and actual worker operation are distinct. The
        // exact preview command owns the worker request used by prepare/apply.
        let id = preview.command.request.operationID
        service.client.armFoundationForQualification(.nativeEntered)
        let pending = Task { await reader.editor.acceptPreview(reader: reader) }
        do {
            try await heldEditorOperation(id, client: service.client)
            reader.observedPage(original.pageIDs[1])
            _ = try await service.client.controlFoundationForQualification(id, action: "release")
        } catch {
            _ = try? await service.client.controlFoundationForQualification(id, action: "release")
            await pending.value; throw error
        }
        await pending.value
        XCTAssertNil(reader.editor.preview); XCTAssertNil(reader.editor.pendingSignature)
        XCTAssertNotNil(reader.editor.errorMessage); XCTAssertFalse(reader.editor.busy)
        XCTAssertTrue(service.client.foundationDrained)
        XCTAssertEqual(service.client.lastFoundationObservationForQualification?.operationID, id, "No apply follows invalidated prepare")
        let unchanged = try await service.snapshot(session: original.sessionID); XCTAssertEqual(unchanged, original)
        reader.cancelPresentation()
    }

    func testActualPreviewAcceptanceRefusesChangedRevisionBeforePrepareOrApply() async throws {
        let (_, service, original) = try await host()
        let reader = ReaderDocumentState(snapshot: original, service: service)
        await reader.loadPresentation(); reader.editor.show()
        await reader.editor.hit(reader: reader, point: .init(x: 80, y: 704))
        let font = try T033Fixtures.font()
        reader.editor.receive(EditorResource(binding: .init(sessionID: original.sessionID, revisionID: original.currentRevisionID!),
            purpose: .font, payload: .font(font), displayName: "T033Synthetic"), reader: reader)
        reader.editor.draft.text = "NEW_T033"; reader.editor.draft.x = 72; reader.editor.draft.y = 640
        reader.editor.draft.width = 300; reader.editor.draft.height = 90
        await reader.editor.submit(reader: reader)
        XCTAssertNotNil(reader.editor.preview)
        let metadata = EditorCommand(request: try command(original, .setMetadata(fields: .init(title: "new revision", author: nil, subject: nil, keywords: nil))), options: .presentation(try .init()))
        guard case .committed(let external, _) = try await call(service, original, .apply(metadata, consent: nil)) else { return XCTFail("Actual other-route revision required") }
        try await reader.model.refresh()
        // Deliberately leave the old preview visible: accept must check current
        // source binding itself, without relying on a view reload clearing it.
        XCTAssertNotNil(reader.editor.preview)
        await reader.editor.acceptPreview(reader: reader)
        XCTAssertNil(reader.editor.preview); XCTAssertNil(reader.editor.pendingSignature)
        XCTAssertNotNil(reader.editor.errorMessage)
        let unchanged = try await service.snapshot(session: original.sessionID); XCTAssertEqual(unchanged, external)
        reader.cancelPresentation()
    }

    func testMetadataAwaitRefusesChangedDraftPageAndRevisionWithoutOverwritingDraftOrCommitting() async throws {
        for change in ["draft", "page", "revision", "load"] {
            let (_, service, original) = try await importedHost(T036Fixtures.pdf(info: "<< /Title (old) /Author (keep) >>"))
            let reader = ReaderDocumentState(snapshot: original, service: service)
            await reader.loadPresentation(); reader.editor.show(.metadata)
            reader.editor.draft.changeTitle = true; reader.editor.draft.title = "PROPOSED"
            // Occupy the existing scheduler with a real other-session commit's
            // owned cleanup; the metadata call then waits on actual admission.
            let url = service.workspaceURL.deletingLastPathComponent().appendingPathComponent("blocker.pdf")
            try T036Fixtures.pdf().write(to: url, options: .withoutOverwriting)
            let blocker: DocumentSession
            if change == "revision" { blocker = original }
            else { blocker = try await service.open(.init(id: UUID(), selectedURL: url, role: .sourceRead)) }
            let command = EditorCommand(request: try self.command(blocker, .setMetadata(fields: .init(title: "blocker", author: nil, subject: nil, keywords: nil))), options: .presentation(try .init()))
            let entered = expectation(description: "actual blocker commit cleanup held")
            let gate = EditorCleanupGate(entered)
            service.observeNextStageCleanupForQualification { _ in await gate.wait() }
            let blocking = Task { try await self.call(service, blocker, .apply(command, consent: nil)) }
            let result = await XCTWaiter.fulfillment(of: [entered], timeout: 10)
            guard result == .completed else { await gate.release(); _ = try? await blocking.value; return XCTFail("Real blocker did not reach cleanup") }
            let pending = Task {
                if change == "load" { await reader.editor.loadMetadata(reader: reader) }
                else { await reader.editor.submit(reader: reader) }
            }
            var queued = false
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while ContinuousClock.now < deadline {
                if let id = reader.model.presentation.operationID, await service.operationIsQueuedForQualification(id) == true { queued = true; break }
                await Task.yield()
            }
            XCTAssertTrue(queued)
            do {
                if change == "page" { reader.observedPage(original.pageIDs[1]) }
                else if change == "revision" { try await reader.model.refresh() }
                else { reader.editor.draft.title = "NEWER_DRAFT" }
            } catch {
                await gate.release(); _ = try? await blocking.value; await pending.value; throw error
            }
            await gate.release()
            guard case .committed(let blockerCommitted, _) = try await blocking.value else { return XCTFail("Actual blocker commit required") }
            await pending.value
            XCTAssertFalse(reader.editor.busy); XCTAssertNil(reader.editor.preview); XCTAssertNil(reader.editor.pendingSignature)
            let unchanged = try await service.snapshot(session: original.sessionID)
            XCTAssertEqual(unchanged, change == "revision" ? blockerCommitted : original)
            XCTAssertNotNil(reader.editor.errorMessage)
            if change == "load" || change == "draft" { XCTAssertEqual(reader.editor.draft.title, "NEWER_DRAFT") }
            reader.cancelPresentation(); try await service.finish()
        }
    }

    private func heldEditorOperation(_ id: UUID, client: DocumentWorkerClient) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        while ContinuousClock.now < deadline {
            if let observed = try? await client.controlFoundationForQualification(id, action: "observe"), observed.phase == .nativeHeld { return }
            await Task.yield()
        }
        _ = try? await client.controlFoundationForQualification(id, action: "release")
        throw OperationError(code: .verificationFailed)
    }
    #endif

    func testVisibleNoteWithoutSavedAPRefusesCandidateAdoptionWithoutCommit() async throws {
        let (files, service, original) = try await host(displayQualified: false)
        let selected = try await hit(service, original)
        let removal = EditorCommand(request: try command(original, .removeElement(token: selected.token)),
            options: try EditorOptions.forRemoval(selected.token))
        await refuses(.unsupportedContent) { _ = try await self.call(service, original, .apply(removal, consent: nil)) }
        let after = try await service.snapshot(session: original.sessionID)
        XCTAssertEqual(after, original)
        let display = try await service.presentationSnapshot(session: original.sessionID, revision: XCTUnwrap(original.currentRevisionID))
        XCTAssertEqual(display.readOnlyData, files.bytes)
    }
    func testPreviewNoCommitDigestRefusalThenRealCommitUndoRedoAndSaveCopy() async throws {
        let (files, service, original) = try await host()
        let selected = try await hit(service, original)
        let request = try command(original, .changeText(token: selected.token, text: "NEW_T033"))
        let font = try await Task.detached { try T033Fixtures.font() }.value
        let resource = EditorResource(binding: .init(sessionID: original.sessionID, revisionID: request.expectedRevisionID),
            purpose: .font, payload: .font(font), displayName: "Explicit test fixture font")
        let proposed = EditorCommand(request: request, options: .text(options: try .init(font: font,
            frame: .init(x: 72, y: 640, width: 300, height: 90)), resource: resource))
        guard case .preview(let preview) = try await call(service, original, .preview(proposed)) else { return XCTFail("Real Core Text preview required") }
        XCTAssertGreaterThan(preview.glyphCount, 0)
        XCTAssertTrue(preview.raster.rgba.contains { $0 < 200 })
        let afterPreview = try await service.snapshot(session: original.sessionID)
        XCTAssertEqual(afterPreview, original, "Preview/cancel does not commit or dirty the PDF")
        let forged = try proposed.acceptingPreview(String(repeating: "0", count: 64))
        await refuses(.fidelityRequiresReview) { _ = try await self.call(service, original, .apply(forged, consent: nil)) }
        let afterRefusal = try await service.snapshot(session: original.sessionID)
        XCTAssertEqual(afterRefusal, original)
        guard case .prepared(nil) = try await call(service, original, .prepare(proposed)) else { return XCTFail("Fresh unsigned policy expected") }
        let accepted = try proposed.acceptingPreview(preview.digest)
        guard case .committed(let edited, let delta) = try await call(service, original, .apply(accepted, consent: nil)) else { return XCTFail("Actual store commit required") }
        XCTAssertEqual(delta.baseRevisionID, original.currentRevisionID)
        XCTAssertTrue(edited.dirty)
        let display = try await service.presentationSnapshot(session: edited.sessionID, revision: XCTUnwrap(edited.currentRevisionID))
        XCTAssertEqual(display.contentHash, edited.revisions.last?.contentHash)
        let observed = try await Task.detached { () -> String in
            let document = try XCTUnwrap(PDFDocument(data: display.readOnlyData))
            return try XCTUnwrap(document.page(at: 0)?.string)
        }.value
        XCTAssertTrue(observed.contains("NEW_T033")); XCTAssertFalse(observed.contains("OLD_T033"))
        _ = try await hit(service, edited)
        await refuses(.revisionConflict) { _ = try await self.call(service, edited, .apply(accepted, consent: nil)) }
        let undone = try await service.undo(session: edited.sessionID, revision: XCTUnwrap(edited.currentRevisionID), redo: false, operationID: UUID())
        XCTAssertEqual(undone.currentRevisionID, original.currentRevisionID); XCTAssertFalse(undone.dirty)
        let redone = try await service.undo(session: undone.sessionID, revision: XCTUnwrap(undone.currentRevisionID), redo: true, operationID: UUID())
        XCTAssertEqual(redone.currentRevisionID, edited.currentRevisionID); XCTAssertTrue(redone.dirty)
        let destination = try fixturePhysical(files.root).appendingPathComponent("T037-new-copy.pdf")
        let saved = try await service.saveCopy(session: redone.sessionID, revision: XCTUnwrap(redone.currentRevisionID),
            selection: .init(id: UUID(), selectedURL: destination, role: .outputWrite), operationID: UUID())
        XCTAssertFalse(saved.dirty); XCTAssertEqual(saved.savedOutputRevisionID, edited.currentRevisionID)
        let afterSaveUndo = try await service.undo(session: saved.sessionID, revision: XCTUnwrap(saved.currentRevisionID), redo: false, operationID: UUID())
        XCTAssertTrue(afterSaveUndo.dirty, "Undo away from the actually saved revision is dirty")
        let afterSaveRedo = try await service.undo(session: saved.sessionID, revision: XCTUnwrap(afterSaveUndo.currentRevisionID), redo: true, operationID: UUID())
        XCTAssertFalse(afterSaveRedo.dirty, "Returning to the actually saved revision is clean")
        let savedBytes = try await Task.detached { try Data(contentsOf: destination) }.value
        XCTAssertEqual(savedBytes, display.readOnlyData)
        await refuses(.nameCollision) { _ = try await service.saveCopy(session: saved.sessionID, revision: XCTUnwrap(saved.currentRevisionID),
            selection: .init(id: UUID(), selectedURL: destination, role: .outputWrite), operationID: UUID()) }
        let sourceBytes = try await Task.detached { try Data(contentsOf: files.root.appendingPathComponent("original.pdf")) }.value
        XCTAssertEqual(sourceBytes, files.bytes)
    }

    func testGeometryAndFourMetadataFieldsComeFromActualNewRevisionBytes() async throws {
        let (_, service, original) = try await importedHost(T036Fixtures.pdf())
        let page = original.pageIDs[0], crop = PDFRect(x: 0, y: 0, width: 180, height: 130)
        let geometry = EditorCommand(request: try command(original, .setPageCrop(pageIDs: [page], cropBox: crop)), options: .presentation(try .init()))
        guard case .committed(let cropped, _) = try await call(service, original, .apply(geometry, consent: nil)) else { return XCTFail("Geometry commit required") }
        let displayed = try await service.presentationSnapshot(session: cropped.sessionID, revision: XCTUnwrap(cropped.currentRevisionID), includePDFBytes: false)
        XCTAssertEqual(displayed.pages[0].geometry.cropBox, crop)
        XCTAssertNotEqual(displayed.revisionID, original.currentRevisionID)
        let fields = MetadataFieldsValue(title: "Current title", author: "", subject: "Current subject", keywords: [])
        let metadata = EditorCommand(request: try command(cropped, .setMetadata(fields: fields)), options: .presentation(try .init()))
        guard case .committed(let edited, _) = try await call(service, cropped, .apply(metadata, consent: nil)),
              case .metadata(let read) = try await call(service, edited, .metadata) else { return XCTFail("Fresh actual metadata required") }
        XCTAssertEqual(read, fields, "Present-empty Info fields cannot be inferred from nil PDFKit projections")
        let newDisplay = try await service.presentationSnapshot(session: edited.sessionID, revision: XCTUnwrap(edited.currentRevisionID), includePDFBytes: false)
        XCTAssertEqual(newDisplay.pages[0].geometry.cropBox, crop)
        XCTAssertEqual(newDisplay.pages[1].geometry, displayed.pages[1].geometry)
    }

    func testCrossRevisionResourceAndCancelledOperationRefuseWithoutCommit() async throws {
        let (_, service, original) = try await host()
        let font = try await Task.detached { try T033Fixtures.font() }.value
        let resource = EditorResource(binding: .init(sessionID: original.sessionID, revisionID: .init(rawValue: UUID())),
            purpose: .font, payload: .font(font), displayName: "Wrong revision")
        let text = EditorCommand(request: try command(original, .addText(pageID: original.pageIDs[0], text: "UNCOMMITTED",
            origin: .init(x: 72, y: 650), style: .init(fontName: "T033Synthetic", fontSize: 18, color: nil, alignment: .left))),
            options: .text(options: try .init(font: font, frame: .init(x: 72, y: 600, width: 300, height: 100)), resource: resource))
        await refuses(.revisionConflict) { _ = try await self.call(service, original, .preview(text)) }
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await self.call(service, original, .metadata)
        }
        await refuses(.cancelled) { _ = try await cancelled.value }
        let after = try await service.snapshot(session: original.sessionID)
        XCTAssertEqual(after, original)
    }

    func testActualPreviewInvalidatesOnDraftSelectionAndRevisionChanges() async throws {
        let (_, service, original) = try await host()
        let reader = ReaderDocumentState(snapshot: original, service: service)
        await reader.loadPresentation()
        reader.editor.show()
        await reader.editor.hit(reader: reader, point: .init(x: 80, y: 704))
        XCTAssertNotNil(reader.editor.selection)
        let font = try await Task.detached { try T033Fixtures.font() }.value
        reader.editor.receive(EditorResource(binding: .init(sessionID: original.sessionID, revisionID: original.currentRevisionID!),
            purpose: .font, payload: .font(font), displayName: "T033Synthetic"), reader: reader)
        reader.editor.draft.text = "NEW_T033"
        reader.editor.draft.x = 72; reader.editor.draft.y = 640
        reader.editor.draft.width = 300; reader.editor.draft.height = 90
        await reader.editor.submit(reader: reader)
        XCTAssertNotNil(reader.editor.preview, "Actual worker preview, not an injected UI success")
        let unchanged = try await service.snapshot(session: original.sessionID)
        XCTAssertEqual(unchanged, original)
        reader.editor.draft.width += 1
        XCTAssertNil(reader.editor.preview)
        await reader.editor.submit(reader: reader)
        XCTAssertNotNil(reader.editor.preview)
        reader.observedPage(original.pageIDs[1])
        XCTAssertNil(reader.editor.preview); XCTAssertNil(reader.editor.selection); XCTAssertNil(reader.editor.resource)
        reader.cancelPresentation()
        XCTAssertFalse(reader.canRead)
    }

    func testExternalSelectedSourceChangeRefusesWithoutCommit() async throws {
        let (files, service, original) = try await host()
        let url = files.root.appendingPathComponent("original.pdf")
        // This is the unique synthetic input owned by this test, never user data.
        addTeardownBlock {
            try await Task.detached {
                let file = try FileHandle(forWritingTo: url)
                do { try file.seek(toOffset: 0); try file.write(contentsOf: files.bytes); try file.truncate(atOffset: UInt64(files.bytes.count)) }
                catch { try file.close(); throw error }
                try file.close()
            }.value
        }
        try await Task.detached {
            let file = try FileHandle(forWritingTo: url)
            do { try file.seekToEnd(); try file.write(contentsOf: Data([10])) }
            catch { try file.close(); throw error }
            try file.close()
        }.value
        await refuses(.sourceChanged) { _ = try await self.call(service, original, .metadata) }
        let unchanged = try await service.snapshot(session: original.sessionID)
        XCTAssertEqual(unchanged, original)
    }

    #if DEBUG
    func testEditorReservationIncludesCommittedStageCleanupAndLateCancellation() async throws {
        let (_, service, original) = try await host()
        let selected = try await hit(service, original)
        let command = EditorCommand(request: try self.command(original, .removeElement(token: selected.token)),
            options: try EditorOptions.forRemoval(selected.token))
        let entered = expectation(description: "real signed edit committed; private cleanup still owned")
        let gate = EditorCleanupGate(entered)
        service.observeNextStageCleanupForQualification { _ in await gate.wait() }
        let model = DocumentSessionViewModel(snapshot: original, actions: service.actions(session: original.sessionID))
        let pending = Task { try await model.editor(.apply(command, consent: nil)) }
        let observed = await XCTWaiter.fulfillment(of: [entered], timeout: 10)
        XCTAssertEqual(observed, .completed)
        guard observed == .completed else { await gate.release(); _ = try? await pending.value; return }
        XCTAssertTrue(model.presentation.isBusy)
        let secondID = UUID()
        let second = Task { try await service.editor(session: original.sessionID, revision: original.currentRevisionID!, input: .metadata, operationID: secondID) }
        var queued = false
        for _ in 0..<100 {
            if await service.operationIsQueuedForQualification(secondID) == true { queued = true; break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(queued, "Second request must remain queued through actual first-operation cleanup")
        await model.cancelCurrentOperation()
        XCTAssertTrue(model.presentation.isBusy)
        await gate.release()
        guard case .committed(let actual, _) = try await pending.value else { return XCTFail("Report actual point-of-no-return commit") }
        XCTAssertEqual(model.snapshot, actual); XCTAssertTrue(model.snapshot.dirty)
        XCTAssertFalse(model.presentation.isBusy)
        await refuses(.revisionConflict) { _ = try await second.value }
    }

    func testT044EditorCancellationBeforeJournalDoesNotCommit() async throws {
        let entered = expectation(description: "Editor snapshot durable, journal not yet committed")
        let gate = EditorCleanupGate(entered)
        let (files, service, original) = try await host(checkpoint: { _ in await gate.waitIfArmed() })
        let selected = try await hit(service, original)
        let command = EditorCommand(request: try self.command(original, .removeElement(token: selected.token)),
            options: try EditorOptions.forRemoval(selected.token))
        let reader = ReaderDocumentState(snapshot: original, service: service)
        defer { reader.cancelPresentation() }
        await reader.loadPresentation()
        XCTAssertTrue(reader.canRead)
        await gate.arm()
        let pending = Task { try await reader.performEditor(.apply(command, consent: nil)) }
        let observed = await XCTWaiter.fulfillment(of: [entered], timeout: 10)
        guard observed == .completed else {
            await reader.model.cancelCurrentOperation()
            await gate.release(); _ = try? await pending.value
            return XCTFail("Mutation did not reach the pre-journal checkpoint")
        }
        let storedBeforeCancellation = try? await service.snapshot(session: original.sessionID)
        XCTAssertEqual(storedBeforeCancellation, original)
        await reader.model.cancelCurrentOperation()
        XCTAssertTrue(reader.model.presentation.cancellationRequested)
        XCTAssertTrue(reader.model.presentation.isBusy)
        await gate.release()
        await refuses(.cancelled) { _ = try await pending.value }
        let storedAfterCancellation = try await service.snapshot(session: original.sessionID)
        XCTAssertEqual(storedAfterCancellation, original)
        XCTAssertEqual(reader.model.snapshot, original)
        XCTAssertEqual(reader.displayPayload?.revisionID, original.currentRevisionID)
        XCTAssertFalse(reader.model.presentation.isBusy)
        XCTAssertEqual(try Data(contentsOf: files.root.appendingPathComponent("original.pdf")), files.bytes)
    }
    #endif

    // T037 approved follow-up: authored before either worker extension.
    func testImportedPresentationActualInspectionDoesNotCommitThenExplicitUserRemoveAndSave() async throws {
        let bytes = T036Fixtures.pdf()
        let (root, service, original) = try await importedHost(bytes)
        guard case .presentations(let rows) = try await call(service, original,
            .hit(page: original.pageIDs[0], point: .init(x: 40, y: 35), kind: .presentation)) else { return XCTFail("Actual typed observation required") }
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(rows.count, 1); XCTAssertEqual(row.primitive, .path)
        XCTAssertEqual(row.selector.token.engineObjectLocator, "pdfium:page-object:0")
        XCTAssertEqual(row.selector.token.boundingQuads, [PDFQuad(lowerLeft: .init(x: 20, y: 20), lowerRight: .init(x: 60, y: 20),
            upperRight: .init(x: 60, y: 50), upperLeft: .init(x: 20, y: 50))])
        let unchanged = try await service.snapshot(session: original.sessionID)
        XCTAssertEqual(unchanged, original, "Read-only inspection changes no revision/history/dirty state")
        let snapshot = try await service.presentationSnapshot(session: original.sessionID, revision: XCTUnwrap(original.currentRevisionID))
        XCTAssertEqual(snapshot.readOnlyData, bytes)
        // The user supplies semantic intent; a red rectangle is not classified as a watermark.
        let spec = PresentationSpecValue(elementID: UUID(), kind: .background, pageIDs: [original.pageIDs[0]], value: "",
            style: nil, color: .init(red: 1, green: 0, blue: 0, alpha: 1), opacity: 1, position: .init(x: 20, y: 20),
            batesPrefix: nil, batesSuffix: nil, batesStart: nil, batesPadding: nil)
        let previous = try PresentationElement(spec: spec, binding: .init(sessionID: original.sessionID, revisionID: original.currentRevisionID!),
            origin: .imported(selectors: [row.selector]))
        let remove = EditorCommand(request: try command(original, .removePresentation(elementID: spec.elementID)),
            options: .presentation(try .init(previous: previous)))
        guard case .committed(let removed, _) = try await call(service, original, .apply(remove, consent: nil)) else { return XCTFail("Normal host commit required") }
        let actual = try await service.presentationSnapshot(session: removed.sessionID, revision: XCTUnwrap(removed.currentRevisionID))
        let before = try T036Fixtures.audit(bytes), after = try T036Fixtures.audit(actual.readOnlyData)
        XCTAssertNotEqual(after.pixels[0], before.pixels[0]); XCTAssertEqual(after.pixels[1], before.pixels[1])
        XCTAssertEqual(after.pixels[2], before.pixels[2])
        let saved = try await service.saveCopy(session: removed.sessionID, revision: XCTUnwrap(removed.currentRevisionID),
            selection: .init(id: UUID(), selectedURL: root.appendingPathComponent("removed-copy.pdf"), role: .outputWrite), operationID: UUID())
        XCTAssertFalse(saved.dirty)
        let savedBytes = try await Task.detached { try Data(contentsOf: root.appendingPathComponent("removed-copy.pdf")) }.value
        XCTAssertEqual(savedBytes, actual.readOnlyData)
        await refuses(.revisionConflict) { _ = try await self.call(service, removed, .apply(remove, consent: nil)) }
    }

    func testImportedPresentationNormalModelExplicitChoiceEditAndPageInvalidation() async throws {
        let (_, service, original) = try await importedHost(T036Fixtures.pdf())
        let reader = ReaderDocumentState(snapshot: original, service: service)
        await reader.loadPresentation(); reader.editor.show(.presentation)
        await reader.editor.hit(reader: reader, point: .init(x: 40, y: 35))
        XCTAssertNil(reader.editor.selectedImportedPresentation, "Even a single presentation row needs explicit user choice")
        let row = try XCTUnwrap(reader.editor.importedPresentations.first)
        reader.editor.chooseImportedPresentation(row, reader: reader)
        reader.editor.draft.presentationKind = .watermark; reader.editor.draft.text = "USER_CHOSEN"
        reader.editor.draft.originX = 80; reader.editor.draft.originY = 200
        await reader.editor.submit(reader: reader)
        XCTAssertNil(reader.editor.errorMessage)
        XCTAssertNotEqual(reader.model.snapshot.currentRevisionID, original.currentRevisionID)
        XCTAssertNil(reader.editor.selectedImportedPresentation)
        let actual = try await service.presentationSnapshot(session: original.sessionID, revision: XCTUnwrap(reader.model.snapshot.currentRevisionID))
        XCTAssertTrue(PDFDocument(data: actual.readOnlyData)?.page(at: 0)?.string?.contains("USER_CHOSEN") == true)
        reader.observedPage(original.pageIDs[1])
        XCTAssertTrue(reader.editor.importedPresentations.isEmpty)
        reader.cancelPresentation()
    }

    func testImportedPresentationWrongBoundsFingerprintLocatorSessionAndSourceRefuse() async throws {
        let bytes = T036Fixtures.pdf()
        let (_, service, original) = try await importedHost(bytes)
        guard case .presentations(let rows) = try await call(service, original,
            .hit(page: original.pageIDs[0], point: .init(x: 40, y: 35), kind: .presentation)) else { return XCTFail("Actual rows required") }
        let actual = try XCTUnwrap(rows.first).selector.token
        let spec = PresentationSpecValue(elementID: UUID(), kind: .background, pageIDs: [original.pageIDs[0]], value: "",
            style: nil, color: .init(red: 0, green: 0, blue: 0, alpha: 1), opacity: 1, position: .init(x: 20, y: 20),
            batesPrefix: nil, batesSuffix: nil, batesStart: nil, batesPadding: nil)
        for mode in 0..<5 {
            var quads = actual.boundingQuads
            if mode == 0 { quads = [.init(lowerLeft: .init(x: 21, y: 20), lowerRight: .init(x: 60, y: 20), upperRight: .init(x: 60, y: 50), upperLeft: .init(x: 21, y: 50))] }
            let token = SelectionToken(sessionID: mode == 3 ? .init(rawValue: UUID()) : actual.sessionID,
                revisionID: mode == 4 ? .init(rawValue: UUID()) : actual.revisionID, pageID: actual.pageID,
                engineObjectLocator: mode == 2 ? "pdfium:page-object:1" : actual.engineObjectLocator,
                boundingQuads: quads, contentFingerprint: mode == 1 ? String(repeating: "0", count: 64) : actual.contentFingerprint)
            do {
                let previous = try PresentationElement(spec: spec, binding: .init(sessionID: original.sessionID, revisionID: original.currentRevisionID!),
                    origin: .imported(selectors: [ContentSelector(token: token)]))
                let remove = EditorCommand(request: try command(original, .removePresentation(elementID: spec.elementID)), options: .presentation(try .init(previous: previous)))
                await refuses(.revisionConflict) { _ = try await self.call(service, original, .apply(remove, consent: nil)) }
            } catch { XCTAssertEqual((error as? OperationError)?.code, .revisionConflict) }
        }
        let unchanged = try await service.snapshot(session: original.sessionID); XCTAssertEqual(unchanged, original)
    }

    func testTypedAttachmentNormalHostCommitRenderAndSavePreservesPayloadAndOtherPages() async throws {
        let (root, service, original) = try await importedHost(T036Fixtures.pdf())
        let payload = Data("T037 inert selected payload /JS /Launch https://example.invalid/ never executed".utf8)
        let attachment = try SelectedAttachmentResource(descriptor: .init(resourceID: UUID(), fileName: "inert.txt", declaredBytes: Int64(payload.count)), bytes: payload)
        let resource = EditorResource(binding: .init(sessionID: original.sessionID, revisionID: original.currentRevisionID!),
            purpose: .attachment, payload: .attachment(attachment), displayName: "inert.txt")
        let add = EditorCommand(request: try command(original, .addAttachment(pageID: original.pageIDs[0], fileName: "inert.txt", resourceID: attachment.descriptor.resourceID)), options: .content(resource: resource))
        guard case .prepared(nil) = try await call(service, original, .prepare(add)),
              case .committed(let edited, _) = try await call(service, original, .apply(add, consent: nil)) else { return XCTFail("Normal Add Attachment commit required") }
        let actual = try await service.presentationSnapshot(session: edited.sessionID, revision: XCTUnwrap(edited.currentRevisionID))
        let tile = try await service.renderPage(session: edited.sessionID, revision: XCTUnwrap(edited.currentRevisionID),
            viewport: .init(pageID: edited.pageIDs[0], pixelWidth: 300, pixelHeight: 400))
        // Actual typed writer's literal closed placement is [20 300 40 320].
        // These interior samples distinguish its fixed marker from retained red page ink.
        for (x, y, expected) in [(24, 86, [UInt8(0), 0, 255, 255]), (30, 90, [UInt8(255), 255, 255, 255]),
                                  (21, 90, [UInt8(255), 255, 255, 255])] {
            let i = y * 1200 + x * 4; XCTAssertEqual(Array(tile.rgba[i..<i+4]), expected)
        }
        let url = root.appendingPathComponent("attachment-copy.pdf")
        _ = try await service.saveCopy(session: edited.sessionID, revision: XCTUnwrap(edited.currentRevisionID), selection: .init(id: UUID(), selectedURL: url, role: .outputWrite), operationID: UUID())
        let saved = try await Task.detached { try Data(contentsOf: url) }.value
        XCTAssertEqual(saved, actual.readOnlyData)
        let syntax = try T035PDFSyntax(saved)
        let savedDocument = try XCTUnwrap(CGPDFDocument(CGDataProvider(data: saved as CFData)!))
        let page = try XCTUnwrap(savedDocument.page(at: 1)?.dictionary)
        var annotations: CGPDFArrayRef?; XCTAssertTrue(CGPDFDictionaryGetArray(page, "Annots", &annotations))
        var annotation: CGPDFDictionaryRef?, fs: CGPDFDictionaryRef?, ef: CGPDFDictionaryRef?, stream: CGPDFStreamRef?, ap: CGPDFObjectRef?
        XCTAssertTrue(CGPDFArrayGetDictionary(try XCTUnwrap(annotations), 0, &annotation))
        XCTAssertFalse(CGPDFDictionaryGetObject(try XCTUnwrap(annotation), "AP", &ap), "Display bytes must never enter canonical/save bytes")
        XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(annotation), "FS", &fs))
        XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(fs), "EF", &ef))
        XCTAssertTrue(CGPDFDictionaryGetStream(try XCTUnwrap(ef), "F", &stream))
        var format = CGPDFDataFormat.raw
        XCTAssertEqual(try XCTUnwrap(CGPDFStreamCopyData(try XCTUnwrap(stream), &format)) as Data, payload)
        XCTAssertNotNil(syntax.trailer[Data("Root".utf8)])
        let before = try T036Fixtures.audit(T036Fixtures.pdf()), after = try T036Fixtures.audit(saved)
        XCTAssertEqual(after.pixels[1], before.pixels[1]); XCTAssertEqual(after.pixels[2], before.pixels[2])
    }

    func testImportedInspectionClosedWireCurrentByteBindingDeniedCancelAndDrain() async throws {
        let f = try T036FixtureBinding.make()
        addTeardownBlock { try FileManager.default.removeItem(at: f.root) }
        let bytes = T036Fixtures.pdf()
        let files = try T036Files.make(bytes, f, .hitTest(pageID: f.pages[0], point: .init(x: 40, y: 35)), previous: nil, media: nil)
        addTeardownBlock { files.close() }
        var wire = FoundationStageRequest(transport: files.request.transport, manifest: files.request.manifest, phase: .presentationInspect)
        let client = DocumentWorkerClient(); addTeardownBlock { await client.close() }
        let reply = try await client.execute(wire, credential: nil, sources: [files.source], stages: [])
        try reply.validate(for: wire); XCTAssertNil(reply.error); XCTAssertNil(reply.stage)
        XCTAssertEqual(reply.importedPresentations?.count, 1)
        XCTAssertEqual(reply.cleanup?.received, 1); XCTAssertEqual(reply.cleanup?.closed, 1); XCTAssertTrue(client.foundationDrained)
        let encoded = try JSONEncoder().encode(wire)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        for field in ["textEditing", "presentation", "readerRender", "unknown"] {
            var changed = object; changed[field] = [:]
            XCTAssertThrowsError(try WorkerTransportCodec.decode(FoundationStageRequest.self, JSONSerialization.data(withJSONObject: changed)))
            changed[field] = NSNull()
            XCTAssertThrowsError(try WorkerTransportCodec.decode(FoundationStageRequest.self, JSONSerialization.data(withJSONObject: changed)))
        }
        let response = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(reply)) as? [String: Any])
        for value in [NSNull(), Array(repeating: try XCTUnwrap((response["importedPresentations"] as? [Any])?.first), count: 65), [["unknown": true]]] as [Any] {
            var changed = response; changed["importedPresentations"] = value
            XCTAssertThrowsError(try FoundationStageReply.decode(JSONSerialization.data(withJSONObject: changed), for: wire))
        }
        wire.presentation = try .init()
        XCTAssertThrowsError(try wire.validate())
        let wrong = try T036Files.make(bytes, f, .hitTest(pageID: f.pages[0], point: .init(x: 40, y: 35)), previous: nil, media: nil, wrongHash: true)
        addTeardownBlock { wrong.close() }
        let bad = FoundationStageRequest(transport: wrong.request.transport, manifest: wrong.request.manifest, phase: .presentationInspect)
        let refused = try await client.execute(bad, credential: nil, sources: [wrong.source], stages: [])
        XCTAssertEqual(refused.error?.code, .sourceChanged); XCTAssertNil(refused.importedPresentations); XCTAssertNil(refused.stage)
        // A second ACTUAL source observed under the same session/revision/page
        // bindings yields its own fingerprint; it cannot select the first PDF.
        let otherFiles = try T036Files.make(T036Fixtures.pdf(info: "<< /Title (SECOND_SOURCE) >>"), f,
            .hitTest(pageID: f.pages[0], point: .init(x: 40, y: 35)), previous: nil, media: nil)
        addTeardownBlock { otherFiles.close() }
        let otherWire = FoundationStageRequest(transport: otherFiles.request.transport, manifest: otherFiles.request.manifest, phase: .presentationInspect)
        let otherReply = try await client.execute(otherWire, credential: nil, sources: [otherFiles.source], stages: [])
        try otherReply.validate(for: otherWire)
        let fromOtherSource = try XCTUnwrap(otherReply.importedPresentations?.first).selector
        XCTAssertNotEqual(fromOtherSource.token.contentFingerprint, reply.importedPresentations?.first?.selector.token.contentFingerprint)
        let intent = PresentationSpecValue(elementID: UUID(), kind: .background, pageIDs: [f.pages[0]], value: "",
            style: nil, color: .init(red: 1, green: 0, blue: 0, alpha: 1), opacity: 1, position: .init(x: 20, y: 20),
            batesPrefix: nil, batesSuffix: nil, batesStart: nil, batesPadding: nil)
        let transplanted = try PresentationElement(spec: intent, binding: f.binding, origin: .imported(selectors: [fromOtherSource]))
        let mutationFiles = try T036Files.make(bytes, f, .removePresentation(elementID: intent.elementID), previous: transplanted, media: nil)
        addTeardownBlock { mutationFiles.close() }
        let transplantation = try await client.execute(mutationFiles.request, credential: nil, sources: [mutationFiles.source], stages: [mutationFiles.stage])
        try transplantation.validate(for: mutationFiles.request)
        XCTAssertEqual(transplantation.error?.code, .revisionConflict); XCTAssertNil(transplantation.stage)
        // Actual signed denied/cancel controls use the same read-only phase and close receipt.
        let protected = try await T028TileFixture.protectedBytes(bytes)
        let denied = try T036Files.make(protected.bytes, f, .hitTest(pageID: f.pages[0], point: .init(x: 40, y: 35)), previous: nil, media: nil)
        addTeardownBlock { denied.close() }
        let deniedWire = FoundationStageRequest(transport: denied.request.transport, manifest: denied.request.manifest, phase: .presentationInspect)
        let denial = try await client.execute(deniedWire, credential: protected.owner, sources: [denied.source], stages: [])
        XCTAssertEqual(denial.error?.code, .permissionDenied); XCTAssertNil(denial.importedPresentations); XCTAssertNil(denial.stage)
        let cancelFiles = try T036Files.make(bytes, f, .hitTest(pageID: f.pages[0], point: .init(x: 40, y: 35)), previous: nil, media: nil)
        addTeardownBlock { cancelFiles.close() }
        let cancelWire = FoundationStageRequest(transport: cancelFiles.request.transport, manifest: cancelFiles.request.manifest, phase: .presentationInspect)
        client.armFoundationForQualification(.nativeEntered)
        let pending = Task { try await client.execute(cancelWire, credential: nil, sources: [cancelFiles.source], stages: []) }
        let id = cancelFiles.request.transport.operation.operationID
        do {
            var held = false
            let deadline = ContinuousClock.now.advanced(by: .seconds(6))
            while ContinuousClock.now < deadline {
                if let observation = try? await client.controlFoundationForQualification(id, action: "observe"), observation.phase == .nativeHeld { held = true; break }
                await Task.yield()
            }
            XCTAssertTrue(held)
            _ = try await client.controlFoundationForQualification(id, action: "cancel")
            _ = try await client.controlFoundationForQualification(id, action: "release")
            let cancelled = try await pending.value
            XCTAssertEqual(cancelled.error?.code, .cancelled); XCTAssertNil(cancelled.importedPresentations)
            try cancelled.validate(for: cancelWire)
            XCTAssertEqual(cancelled.cleanup?.closed, 1); XCTAssertTrue(client.foundationDrained)
            let fresh = try await client.execute(cancelWire, credential: nil, sources: [cancelFiles.source], stages: [])
            try fresh.validate(for: cancelWire); XCTAssertNil(fresh.error); XCTAssertEqual(fresh.importedPresentations?.count, 1)
        } catch {
            _ = try? await client.controlFoundationForQualification(id, action: "release")
            pending.cancel(); _ = try? await pending.value; throw error
        }
    }

    /// T044 source-only regression: normal signed worker and native host models,
    /// with no UI typing, launch hook, synthetic success or Save As/T045 work.
    func testT044EditorAttachmentRemovalRetainsExactReviewSurvivorsAcrossHistoryAndSessions() async throws {
        try await assertT044EditorAttachmentRemoval(cancelAfterCommit: false)
    }

    #if DEBUG
    func testT044EditorCancellationAfterDurableCommitAcknowledgesExactAttachmentRemoval() async throws {
        try await assertT044EditorAttachmentRemoval(cancelAfterCommit: true)
    }
    #endif

    private func assertT044EditorAttachmentRemoval(cancelAfterCommit: Bool) async throws {
        let (root, service, original) = try await importedHost(T039ReviewFixture.pdf())
        let reader = ReaderDocumentState(snapshot: original, service: service)
        defer { reader.cancelPresentation() }
        await reader.loadPresentation()
        XCTAssertTrue(reader.canRead)
        let page = original.pageIDs[1]
        reader.observedPage(page); reader.review.show()
        reader.review.draft.tool = .ink
        reader.review.draft.points = "40,100;140,140"
        let inkBase = reader.model.snapshot.currentRevisionID
        await reader.review.submit(reader: reader)
        // Submission also refreshes the separate comment projection; its
        // error does not mean the edit failed. Require an actual new revision.
        XCTAssertNotEqual(reader.model.snapshot.currentRevisionID, inkBase, reader.review.errorMessage ?? "Ink must commit")
        XCTAssertNil(reader.review.errorMessage, "A refused comment refresh must not report the committed Ink as a failed edit")
        XCTAssertEqual(reader.review.status, "Annotation committed")
        let ink = try XCTUnwrap(reader.review.creations(reader: reader).first)
        XCTAssertEqual(ink.tool, .ink)
        // The mixed T039 source has actual non-UUID comments. Strict listing
        // still refuses; a landed edit must not turn that refusal into an empty list.
        await refuses(.unsupportedContent) {
            _ = try await reader.listReviewComments(.init(query: nil, author: nil, includeHidden: true))
        }
        XCTAssertNil(reader.review.comments)
        XCTAssertTrue(reader.review.currentCommentsUnavailableMessage(reader: reader)?.hasPrefix("Comments unavailable.") == true)
        XCTAssertNil(reader.review.errorMessage)
        XCTAssertEqual(reader.review.status, "Annotation committed")

        var attachments = [ReviewViewModel.Created]()
        for name in ["retained.txt", "removed.txt"] {
            let attachmentBase = reader.model.snapshot.currentRevisionID
            let prior = Set(reader.review.creations(reader: reader).map(\.id))
            let payload = Data((name + " selected inert bytes\n").utf8)
            let descriptor = try AttachmentDescriptor(resourceID: UUID(), fileName: name, declaredBytes: Int64(payload.count))
            let resource = try SelectedAttachmentResource(descriptor: descriptor, bytes: payload)
            reader.review.draft.tool = .attachment
            // Deliberately overlapping geometry: only the actual selected source
            // occurrence's stored UUID can distinguish the removed attachment.
            reader.review.draft.x = 40; reader.review.draft.y = 40
            reader.review.draft.width = 20; reader.review.draft.height = 20
            reader.review.receive(.init(binding: .init(sessionID: original.sessionID,
                revisionID: try XCTUnwrap(reader.model.snapshot.currentRevisionID)), purpose: .attachment,
                payload: .attachment(resource), displayName: name), reader: reader)
            await reader.review.submit(reader: reader)
            XCTAssertNotEqual(reader.model.snapshot.currentRevisionID, attachmentBase, reader.review.errorMessage ?? "Attachment must commit")
            XCTAssertNil(reader.review.errorMessage, "Comment listing is separate from the committed attachment edit")
            XCTAssertEqual(reader.review.status, "Annotation committed")
            let added = try XCTUnwrap(reader.review.creations(reader: reader).first { !prior.contains($0.id) })
            XCTAssertEqual(added.tool, .attachment); attachments.append(added)
        }
        let retained = attachments[0], removed = attachments[1]
        let before = reader.model.snapshot
        XCTAssertEqual(reader.review.creations(reader: reader), [ink, retained, removed])
        reader.review.select(removed, reader: reader)
        XCTAssertEqual(reader.review.selectedID, removed.id)
        reader.editor.show(.attachment)
        await reader.editor.hit(reader: reader, point: .init(x: 50, y: 50))
        XCTAssertNil(reader.editor.errorMessage)
        XCTAssertEqual(reader.editor.elements.count, 2, "Both overlapping source occurrences require explicit choice")
        let selected = try XCTUnwrap(reader.editor.elements.first {
            if case .attachment(let descriptor) = $0.payload { return descriptor.fileName == "removed.txt" }
            return false
        })
        reader.editor.choose(selected, reader: reader)
        let command = try reader.editor.makeCommand(reader: reader)
        let observedIdentity = try await service.attachmentRemovalIdentity(command)
        let identity = try XCTUnwrap(observedIdentity)
        XCTAssertEqual(identity.source, .init(sessionID: original.sessionID, revisionID: try XCTUnwrap(before.currentRevisionID)))
        XCTAssertEqual(identity.pageID, page); XCTAssertEqual(identity.annotationID, removed.id)
        XCTAssertFalse(command.preservation.preserved.contains(.annotations), "No broader preservation claim")
        #if DEBUG
        if cancelAfterCommit {
            try await assertT044LateCancellation(reader: reader, service: service, command: command, before: before)
        } else {
            await reader.editor.submit(reader: reader)
            XCTAssertNil(reader.editor.errorMessage)
        }
        #else
        await reader.editor.submit(reader: reader)
        XCTAssertNil(reader.editor.errorMessage)
        #endif
        let after = reader.model.snapshot
        XCTAssertNotEqual(after.currentRevisionID, before.currentRevisionID)
        XCTAssertEqual(reader.review.creations(reader: reader), [ink, retained])
        XCTAssertNil(reader.review.selectedID); XCTAssertEqual(reader.review.annotationUUID, "")
        XCTAssertNil(reader.review.resource); XCTAssertNil(reader.editor.selection)
        reader.review.select(removed, reader: reader)
        XCTAssertNil(reader.review.selectedID, "A row from the old revision cannot select the removed UUID")

        let snapshot = try await service.presentationSnapshot(session: after.sessionID, revision: XCTUnwrap(after.currentRevisionID))
        let document = try XCTUnwrap(PDFDocument(data: snapshot.readOnlyData))
        let annotations = try XCTUnwrap(document.page(at: 1)).annotations
        func annotation(_ id: UUID) -> PDFAnnotation? {
            annotations.first { ($0.value(forAnnotationKey: PDFAnnotationKey(rawValue: "NM")) as? String)
                .flatMap { UUID(uuidString: $0) } == id }
        }
        XCTAssertEqual(annotation(ink.id)?.type, "Ink")
        XCTAssertEqual(annotation(retained.id)?.type, "FileAttachment")
        XCTAssertNil(annotation(removed.id), "Read actual committed PDF bytes independently of the creation list")
        XCTAssertEqual(annotations.filter { $0.type == "FileAttachment" }.count, 1)
        let originalAnnotations = try T039ReviewFixture.inspect(T039ReviewFixture.pdf())
        let committedAnnotations = try T039ReviewFixture.inspect(snapshot.readOnlyData)
        for historicalID in ["markup", "ink", "thread-root", "thread-reply"] {
            let originalAnnotation = try XCTUnwrap(originalAnnotations[historicalID])
            let committedAnnotation = try XCTUnwrap(committedAnnotations[historicalID], historicalID)
            for field in ["Subtype", "Contents", "IRT"] {
                XCTAssertEqual(committedAnnotation[field], originalAnnotation[field], "\(historicalID) \(field)")
            }
        }
        reader.review.select(ink, reader: reader); XCTAssertEqual(reader.review.selectedID, ink.id)
        await reader.moveHistory(redo: false)
        XCTAssertEqual(reader.model.snapshot.currentRevisionID, before.currentRevisionID)
        XCTAssertEqual(reader.review.creations(reader: reader), [ink, retained, removed])
        XCTAssertNil(reader.review.selectedID)
        reader.review.select(removed, reader: reader); XCTAssertEqual(reader.review.selectedID, removed.id)
        await reader.moveHistory(redo: true)
        XCTAssertEqual(reader.model.snapshot.currentRevisionID, after.currentRevisionID)
        XCTAssertEqual(reader.review.creations(reader: reader), [ink, retained])
        XCTAssertNil(reader.review.selectedID)

        let (_, otherService, other) = try await importedHost(snapshot.readOnlyData)
        let otherReader = ReaderDocumentState(snapshot: other, service: otherService)
        defer { otherReader.cancelPresentation() }
        await otherReader.loadPresentation()
        XCTAssertTrue(reader.review.creations(reader: otherReader).isEmpty, "Local ownership never crosses sessions")
        otherReader.review.select(ink, reader: otherReader); XCTAssertNil(otherReader.review.selectedID)
        // A later genuine Review commit must inherit the surviving rows.
        reader.review.draft.tool = .ink
        reader.review.draft.points = "70,160;110,170"
        await reader.review.submit(reader: reader)
        XCTAssertNotEqual(reader.model.snapshot.currentRevisionID, after.currentRevisionID, reader.review.errorMessage ?? "Subsequent Ink must commit")
        XCTAssertNil(reader.review.errorMessage, "A later successful edit must also survive a refused comment refresh")
        XCTAssertEqual(reader.review.status, "Annotation committed")
        let final = reader.review.creations(reader: reader)
        XCTAssertEqual(Array(final.prefix(2)), [ink, retained]); XCTAssertEqual(final.count, 3)
        XCTAssertFalse(final.contains(removed))
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("original.pdf")), T039ReviewFixture.pdf())
    }

    #if DEBUG
    private func assertT044LateCancellation(reader: ReaderDocumentState, service: ReaderDocumentService,
                                           command: EditorCommand, before: DocumentSession) async throws {
        let entered = expectation(description: "Editor journal committed before acknowledgement")
        let gate = EditorCleanupGate(entered)
        let operationID = command.request.operationID
        ReaderDocumentService.observeEditorCommitForQualification(operationID: operationID, observer: { await gate.wait() })
        defer { ReaderDocumentService.observeEditorCommitForQualification(operationID: operationID, observer: nil) }
        let pending = Task { try await reader.performEditor(.apply(command, consent: nil)) }
        let observed = await XCTWaiter.fulfillment(of: [entered], timeout: 10)
        guard observed == .completed else {
            await gate.release(); _ = try? await pending.value
            return XCTFail("Mutation did not reach the durable commit checkpoint")
        }
        let storedBeforeCancellation = try? await service.snapshot(session: before.sessionID)
        XCTAssertEqual(reader.model.snapshot, before, "The model has not acknowledged the committed edit yet")
        await reader.model.cancelCurrentOperation()
        XCTAssertTrue(reader.model.presentation.cancellationRequested)
        XCTAssertTrue(reader.model.presentation.isBusy)
        await gate.release()
        let expected = try XCTUnwrap(storedBeforeCancellation)
        let committedRevisionID = try XCTUnwrap(expected.currentRevisionID)
        let committedRevision = try XCTUnwrap(expected.revisions.first { $0.revisionID == committedRevisionID })
        XCTAssertNotEqual(committedRevisionID, before.currentRevisionID)
        XCTAssertEqual(expected.revisions.count, before.revisions.count + 1)
        XCTAssertEqual(committedRevision.verificationState, .verified)
        XCTAssertEqual(committedRevision.parentRevisionID, before.currentRevisionID)
        XCTAssertEqual(committedRevision.triggeringOperationID, operationID)
        guard case .committed(let acknowledged, let delta) = try await pending.value else {
            return XCTFail("A durable edit must return its exact committed receipt after cancellation")
        }
        XCTAssertEqual(acknowledged, expected)
        XCTAssertEqual(delta.baseRevisionID, before.currentRevisionID)
        XCTAssertEqual(delta.newRevisionID, committedRevisionID)
        let storedAfterAcknowledgement = try await service.snapshot(session: before.sessionID)
        XCTAssertEqual(storedAfterAcknowledgement, expected)
        XCTAssertEqual(reader.model.snapshot, expected)
        XCTAssertEqual(reader.displayPayload?.revisionID, committedRevisionID)
        XCTAssertTrue(reader.canRead)
        XCTAssertNil(reader.errorMessage)
        XCTAssertFalse(reader.model.presentation.isBusy)
    }
    #endif

    func testT044StrictCommentListingFailureStaysInReviewSidebar() async throws {
        let reader = try await readerWithT044CommittedInk()
        defer { reader.cancelPresentation() }
        let committed = reader.model.snapshot
        XCTAssertNil(reader.errorMessage, "The automatic strict refresh must not poison the reader banner")
        XCTAssertTrue(reader.canRead)
        XCTAssertEqual(reader.displayPayload?.revisionID, committed.currentRevisionID)
        reader.model.reportFocus(.search)
        await refuses(.unsupportedContent) {
            _ = try await reader.listReviewComments(.init(query: nil, author: nil, includeHidden: true))
        }
        XCTAssertNil(reader.errorMessage)
        XCTAssertEqual(reader.model.presentation.focus, .search)
        XCTAssertEqual(reader.model.snapshot, committed)
        XCTAssertNil(reader.review.comments)
        XCTAssertTrue(reader.review.currentCommentsUnavailableMessage(reader: reader)?.hasPrefix("Comments unavailable.") == true)
        XCTAssertNil(reader.review.errorMessage)
        XCTAssertEqual(reader.review.status, "Annotation committed")
    }

    func testT044CommentListingFailureSurvivesLocalFiltersWithinReviewPanel() async throws {
        let reader = try await readerWithT044CommittedInk()
        defer { reader.cancelPresentation() }
        let committed = reader.model.snapshot
        let message = try XCTUnwrap(reader.review.currentCommentsUnavailableMessage(reader: reader))
        let ink = try XCTUnwrap(reader.review.creations(reader: reader).first)
        reader.review.select(ink, reader: reader)
        XCTAssertEqual(reader.review.selectedID, ink.id)
        reader.review.query = "Ink"
        XCTAssertNil(reader.review.selectedID)
        XCTAssertEqual(reader.review.currentCommentsUnavailableMessage(reader: reader), message)
        reader.review.authorFilter = "Reviewer"
        XCTAssertEqual(reader.review.currentCommentsUnavailableMessage(reader: reader), message)
        reader.review.includeHidden = true
        XCTAssertEqual(reader.review.currentCommentsUnavailableMessage(reader: reader), message)
        XCTAssertEqual(reader.model.snapshot, committed)
        XCTAssertFalse(reader.review.hasCurrentComments(reader: reader))
        XCTAssertNil(reader.review.comments)
        reader.review.hide()
        XCTAssertNil(reader.review.currentCommentsUnavailableMessage(reader: reader))
        reader.review.show()
        XCTAssertNil(reader.review.currentCommentsUnavailableMessage(reader: reader))
        await reader.review.refresh(reader: reader)
        XCTAssertEqual(reader.review.currentCommentsUnavailableMessage(reader: reader), message)
        await reader.moveHistory(redo: false)
        XCTAssertNotEqual(reader.model.snapshot.currentRevisionID, committed.currentRevisionID)
        XCTAssertNil(reader.review.currentCommentsUnavailableMessage(reader: reader))
    }

    private func readerWithT044CommittedInk() async throws -> ReaderDocumentState {
        let (_, service, original) = try await importedHost(T039ReviewFixture.pdf())
        let reader = ReaderDocumentState(snapshot: original, service: service)
        await reader.loadPresentation()
        XCTAssertTrue(reader.canRead)
        reader.observedPage(original.pageIDs[1]); reader.review.show()
        reader.review.draft.tool = .ink
        reader.review.draft.points = "40,100;140,140"
        await reader.review.submit(reader: reader)
        XCTAssertNotEqual(reader.model.snapshot.currentRevisionID, original.currentRevisionID)
        XCTAssertEqual(reader.review.status, "Annotation committed")
        return reader
    }

    private func importedHost(_ bytes: Data) async throws -> (URL, ReaderDocumentService, DocumentSession) {
        let root = try fixturePhysical(FileManager.default.temporaryDirectory).appendingPathComponent("T037-approved-" + UUID().uuidString)
        try await Task.detached { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]); try bytes.write(to: root.appendingPathComponent("original.pdf"), options: .withoutOverwriting) }.value
        addTeardownBlock {
            try await Task.detached { XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("original.pdf")), bytes); try FileManager.default.removeItem(at: root) }.value
        }
        let storeRoot = root.appendingPathComponent("host-store")
        let service = try ReaderDocumentService(store: SessionStore(rootURL: storeRoot), workspaceURL: storeRoot, client: DocumentWorkerClient())
        addTeardownBlock { try await service.finish() }
        let session: DocumentSession
        let sourceURL = root.appendingPathComponent("original.pdf")
        do { session = try await service.open(.init(id: UUID(), selectedURL: sourceURL, role: .sourceRead)) }
        catch { XCTFail("T037 imported source OPEN failed before editor: \(error)"); throw error }
        return (root, service, session)
    }

    private func host(displayQualified: Bool = true,
                      checkpoint: (@Sendable (SessionPersistenceCheckpoint) async throws -> Void)? = nil) async throws
        -> (T033Fixtures, ReaderDocumentService, DocumentSession) {
        let files = try await Task.detached { try T033Fixtures.make(variant: displayQualified ? "t037-display" : "ordinary", subset: false) }.value
        addTeardownBlock { try files.finish() }
        let physicalRoot = try fixturePhysical(files.root)
        let root = physicalRoot.appendingPathComponent("host-store")
        let service = try ReaderDocumentService(store: SessionStore(rootURL: root, checkpoint: checkpoint),
            workspaceURL: root, client: DocumentWorkerClient())
        addTeardownBlock { try await service.finish() }
        let session: DocumentSession
        do { session = try await service.open(.init(id: UUID(), selectedURL: physicalRoot.appendingPathComponent("original.pdf"), role: .sourceRead)) }
        catch { XCTFail("T037 text source OPEN failed before editor: \(error)"); throw error }
        return (files, service, session)
    }
    private func command(_ session: DocumentSession, _ command: EditingCommand) throws -> OperationRequest {
        .init(operationID: UUID(), sessionID: session.sessionID, expectedRevisionID: try XCTUnwrap(session.currentRevisionID),
            command: .content(command: command), idempotencyKey: UUID())
    }
    private func call(_ service: ReaderDocumentService, _ session: DocumentSession, _ input: EditorServiceInput) async throws -> EditorServiceResult {
        return try await service.editor(session: session.sessionID, revision: XCTUnwrap(session.currentRevisionID), input: input, operationID: UUID())
    }
    // Only resolve paths of these test-owned constructions, never product
    // selections. Foundation can preserve /var while O_NOFOLLOW_ANY refuses it.
    private func fixturePhysical(_ url: URL) throws -> URL {
        guard let path = realpath(url.path, nil) else { throw OperationError(code: .verificationFailed) }
        defer { free(path) }
        return URL(fileURLWithPath: String(cString: path), isDirectory: true)
    }
    private func hit(_ service: ReaderDocumentService, _ session: DocumentSession) async throws -> ContentElement {
        guard case .elements(let values) = try await call(service, session, .hit(page: session.pageIDs[0], point: .init(x: 80, y: 704), kind: .text)) else {
            throw OperationError(code: .verificationFailed)
        }
        return try XCTUnwrap(values.first)
    }
    private func refuses(_ code: OperationErrorCode, _ body: () async throws -> Void) async {
        do { try await body(); XCTFail("Expected \(code.rawValue)") } catch { XCTAssertEqual((error as? OperationError)?.code, code) }
    }
}

#if DEBUG
private actor EditorCleanupGate {
    let entered: XCTestExpectation
    var continuation: CheckedContinuation<Void, Never>?
    var released = false
    var armed = false
    init(_ entered: XCTestExpectation) { self.entered = entered }
    func arm() { armed = true }
    func waitIfArmed() async {
        guard armed else { return }
        armed = false
        await wait()
    }
    func wait() async {
        entered.fulfill()
        if !released { await withCheckedContinuation { continuation = $0 } }
    }
    func release() { released = true; continuation?.resume(); continuation = nil }
}
#endif
