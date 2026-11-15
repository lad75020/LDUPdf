import Foundation
import Darwin
import SwiftUI
import XCTest
@testable import LDUPdf

@MainActor final class EditorVisualSnapshotTests: XCTestCase {
    /// Actual worker values populate the new list/selection state. References
    /// remain parent-owned; no recorded candidate constitutes visual approval.
    func testImportedPresentationRowsAndExplicitSelectionInLightAndDark() async throws {
        try await ReaderVisualSnapshotHarness.requirePinnedEnvironment(settings: "T037/visual-settings.json")
        let fixture = try T036FixtureBinding.make(), bytes = T036Fixtures.pdf()
        let physicalRoot = try Self.physical(fixture.root)
        let url = physicalRoot.appendingPathComponent("original.pdf")
        try await Task.detached { try bytes.write(to: url, options: .withoutOverwriting) }.value
        addTeardownBlock {
            try await Task.detached { XCTAssertEqual(try Data(contentsOf: url), bytes); try FileManager.default.removeItem(at: fixture.root) }.value
        }
        let root = physicalRoot.appendingPathComponent("editor-visual-store")
        let service = try ReaderDocumentService(store: SessionStore(rootURL: root), workspaceURL: root, client: DocumentWorkerClient())
        addTeardownBlock { try await service.finish() }
        let session = try await service.open(.init(id: UUID(), selectedURL: url, role: .sourceRead))
        var listDraft: EditorDraft?
        for scheme in [ColorScheme.light, .dark] {
            let reader = ReaderDocumentState(snapshot: session, service: service)
            defer { reader.cancelPresentation() }
            await reader.loadPresentation()
            reader.editor.show(.presentation)
            XCTAssertTrue(reader.canRead); XCTAssertNil(reader.errorMessage)
            XCTAssertNil(reader.editor.resource); XCTAssertNil(reader.editor.preview); XCTAssertNil(reader.editor.errorMessage)
            await reader.editor.hit(reader: reader, point: .init(x: 40, y: 35))
            let row = try XCTUnwrap(reader.editor.importedPresentations.first)
            XCTAssertNil(reader.editor.selectedImportedPresentation)
            XCTAssertEqual(reader.editor.draft.action, .add)
            XCTAssertNil(reader.editor.selection); XCTAssertNil(reader.editor.resource)
            XCTAssertNil(reader.editor.errorMessage)
            if let listDraft { XCTAssertEqual(reader.editor.draft, listDraft) }
            else { listDraft = reader.editor.draft }
            let suffix = scheme == .light ? "light" : "dark"
            let content = HStack(spacing: 0) {
                ReaderView(state: reader, managesDisplayLifetime: false)
                Divider(); EditorView(reader: reader)
            }
            let list = try await ReaderVisualSnapshotHarness.captureRoot(content, scheme: scheme,
                size: .init(width: 1400, height: 900), requiresTile: true)
            try await ReaderVisualSnapshotHarness.compare(list, name: "editor-imported-list-" + suffix)
            reader.editor.chooseImportedPresentation(row, reader: reader)
            XCTAssertEqual(reader.editor.draft.action, .change)
            XCTAssertNotNil(reader.editor.selectedImportedPresentation)
            let selected = try await ReaderVisualSnapshotHarness.captureRoot(content, scheme: scheme,
                size: .init(width: 1400, height: 900), requiresTile: true)
            try await ReaderVisualSnapshotHarness.compare(selected, name: "editor-imported-selection-" + suffix)
            let unchanged = try await service.snapshot(session: session.sessionID); XCTAssertEqual(unchanged, session)
        }
    }

    /// Reuses the existing NSWindow paint-completion/opaque capture helper and
    /// pin/record/compare policy. Parent approves new references and compares
    /// twice. Recording candidates is deliberately not a passing test.
    func testEditorSelectionAndErrorInLightAndDark() async throws {
        try await ReaderVisualSnapshotHarness.requirePinnedEnvironment(settings: "T037/visual-settings.json")
        // Original ordinary keeps its no-AP Text refusal. The additive parent-
        // qualified variant supplies only that note's literal saved appearance.
        let files = try await Task.detached { try T033Fixtures.make(variant: "t037-display", subset: false) }.value
        addTeardownBlock { try files.finish() }
        let physicalRoot = try Self.physical(files.root)
        let root = physicalRoot.appendingPathComponent("editor-visual-store")
        let service = try ReaderDocumentService(store: SessionStore(rootURL: root), workspaceURL: root, client: DocumentWorkerClient())
        addTeardownBlock { try await service.finish() }
        let session = try await service.open(.init(id: UUID(), selectedURL: physicalRoot.appendingPathComponent("original.pdf"), role: .sourceRead))
        let fontURL = physicalRoot.appendingPathComponent("selected-ui-font.ttf")
        try await Task.detached {
            let bytes = try Data(contentsOf: URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Andale Mono.ttf"))
            guard !bytes.isEmpty, bytes.count <= 262_144, bytes.prefix(4) == Data([0, 1, 0, 0]) else {
                throw OperationError(code: .unsupportedContent)
            }
            try bytes.write(to: fontURL, options: .withoutOverwriting)
        }.value
        var selectionDraft: EditorDraft?
        for scheme in [ColorScheme.light, .dark] {
            // A new model makes both appearances start with the same verified
            // session, default draft and no inherited font/review/error state.
            let reader = ReaderDocumentState(snapshot: session, service: service)
            defer { reader.cancelPresentation() }
            await reader.loadPresentation(); reader.editor.show()
            XCTAssertTrue(reader.canRead); XCTAssertNil(reader.errorMessage)
            XCTAssertEqual(reader.editor.draft, EditorDraft())
            XCTAssertNil(reader.editor.resource); XCTAssertNil(reader.editor.preview); XCTAssertNil(reader.editor.errorMessage)
            await reader.editor.hit(reader: reader, point: .init(x: 80, y: 704))
            XCTAssertNotNil(reader.editor.selection)
            XCTAssertNil(reader.editor.resource); XCTAssertNil(reader.editor.preview); XCTAssertNil(reader.editor.errorMessage)
            if let selectionDraft { XCTAssertEqual(reader.editor.draft, selectionDraft) }
            else { selectionDraft = reader.editor.draft }
            let suffix = scheme == .light ? "light" : "dark"
            let root = HStack(spacing: 0) {
                ReaderView(state: reader, managesDisplayLifetime: false)
                Divider(); EditorView(reader: reader)
            }
            let selected = try await ReaderVisualSnapshotHarness.captureRoot(root, scheme: scheme,
                size: .init(width: 1400, height: 900), requiresTile: true)
            try await ReaderVisualSnapshotHarness.compare(selected, name: "editor-selection-" + suffix)
            let resource = try await EditorResource.read(.init(id: UUID(), selectedURL: fontURL, role: .sourceRead),
                binding: .init(sessionID: session.sessionID, revisionID: XCTUnwrap(session.currentRevisionID)), purpose: .font)
            reader.editor.receive(resource, reader: reader)
            XCTAssertEqual(reader.editor.resource, resource)
            reader.editor.draft.text = "NEW_T033"
            reader.editor.draft.x = 72; reader.editor.draft.y = 640
            reader.editor.draft.width = 300; reader.editor.draft.height = 90
            await reader.editor.submit(reader: reader)
            let preview = try XCTUnwrap(reader.editor.preview, "Actual worker preview required for preview snapshot")
            // Capture the actual returned review value in the existing native
            // harness; no synthetic success, accept, baseline or raster bytes.
            reader.editor.cancelReview()
            let review = EditorTextPreviewView(preview: preview.value, accept: {}, cancel: {})
            let previewPNG = try await ReaderVisualSnapshotHarness.captureRoot(review, scheme: scheme,
                size: .init(width: 478, height: 540), requiresTile: false)
            try await ReaderVisualSnapshotHarness.compare(previewPNG, name: "editor-text-preview-" + suffix)
            let unchanged = try await service.snapshot(session: session.sessionID); XCTAssertEqual(unchanged, session)
            // A real unsupported empty text edit reaches the actual model/host
            // admission refusal; no fabricated bitmap or draw counter.
            reader.editor.draft.text = ""
            await reader.editor.submit(reader: reader)
            XCTAssertNotNil(reader.editor.errorMessage)
            let error = try await ReaderVisualSnapshotHarness.captureRoot(root, scheme: scheme,
                size: .init(width: 1400, height: 900), requiresTile: true)
            try await ReaderVisualSnapshotHarness.compare(error, name: "editor-error-" + suffix)
            let afterError = try await service.snapshot(session: session.sessionID); XCTAssertEqual(afterError, session)
        }
    }
    func testBackgroundInspectorOmitsTextBaselineControlsInLightAndDark() async throws {
        try await ReaderVisualSnapshotHarness.requirePinnedEnvironment(settings: "T037/visual-settings.json")
        let fixture = try T036FixtureBinding.make(), bytes = T036Fixtures.pdf()
        let physicalRoot = try Self.physical(fixture.root), url = physicalRoot.appendingPathComponent("original.pdf")
        try bytes.write(to: url, options: .withoutOverwriting)
        addTeardownBlock { try FileManager.default.removeItem(at: fixture.root) }
        let root = physicalRoot.appendingPathComponent("editor-visual-store")
        let service = try ReaderDocumentService(store: SessionStore(rootURL: root), workspaceURL: root, client: DocumentWorkerClient())
        addTeardownBlock { try await service.finish() }
        let session = try await service.open(.init(id: UUID(), selectedURL: url, role: .sourceRead))
        for scheme in [ColorScheme.light, .dark] {
            let reader = ReaderDocumentState(snapshot: session, service: service)
            defer { reader.cancelPresentation() }
            await reader.loadPresentation(); reader.editor.show(.presentation)
            reader.editor.draft.presentationKind = .background; reader.editor.draft.range = "2-3"; reader.editor.draft.blue = 1
            XCTAssertTrue(reader.canRead); XCTAssertNil(reader.errorMessage)
            XCTAssertNil(reader.editor.selection); XCTAssertNil(reader.editor.selectedImportedPresentation)
            XCTAssertNil(reader.editor.resource); XCTAssertNil(reader.editor.preview); XCTAssertNil(reader.editor.errorMessage)
            // Inspect the real command value without submitting or mutating the
            // session: a background has no text style or baseline/position.
            let command = try reader.editor.makeCommand(reader: reader)
            guard case .setPresentation(let spec)? = command.command else {
                XCTFail("Expected an actual background command"); return
            }
            XCTAssertEqual(spec.kind, .background); XCTAssertEqual(spec.pageIDs, Array(session.pageIDs[1...2]))
            XCTAssertEqual(spec.value, ""); XCTAssertNil(spec.style); XCTAssertNil(spec.position)
            XCTAssertEqual(spec.color, PDFColorValue(red: 0, green: 0, blue: 1, alpha: 1))
            let content = HStack(spacing: 0) {
                ReaderView(state: reader, managesDisplayLifetime: false)
                Divider(); EditorView(reader: reader)
            }
            let png = try await ReaderVisualSnapshotHarness.captureRoot(content, scheme: scheme,
                size: .init(width: 1400, height: 900), requiresTile: true)
            try await ReaderVisualSnapshotHarness.compare(png, name: "editor-background-" + (scheme == .light ? "light" : "dark"))
            let unchanged = try await service.snapshot(session: session.sessionID); XCTAssertEqual(unchanged, session)
        }
    }

    /// Test-owned roots only; never resolve an ordinary product-selected URL.
    private static func physical(_ root: URL) throws -> URL {
        guard let path = realpath(root.path, nil) else { throw OperationError(code: .verificationFailed) }
        defer { free(path) }
        return URL(fileURLWithPath: String(cString: path), isDirectory: true)
    }
}
