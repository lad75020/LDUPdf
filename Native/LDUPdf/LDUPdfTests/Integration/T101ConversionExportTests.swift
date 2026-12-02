import Foundation
import ImageIO
import XCTest
@testable import LDUPdf

@MainActor final class T101ConversionExportTests: XCTestCase {
    func testContainerRejectsInvalidLengthsHashesAndEntryCount() throws {
        let bytes = Data([1, 2])
        let hash = FoundationStageHostIO.hash(bytes)
        let entry = T101Artifact(byteCount: bytes.count, sha256: hash)
        XCTAssertEqual(try T101Publication.split(bytes, manifest: [entry]), [bytes])
        let singleByte = Data([1])
        let excess = Array(repeating: T101Artifact(byteCount: 1, sha256: FoundationStageHostIO.hash(singleByte)), count: 102)
        let malformed: [(Data, [T101Artifact])] = [
            (singleByte, [entry]), (bytes + singleByte, [entry]),
            (bytes, [.init(byteCount: 2, sha256: FoundationStageHostIO.hash(singleByte))]),
            (bytes, [.init(byteCount: 0, sha256: FoundationStageHostIO.hash(Data())), entry]),
            (Data(repeating: 1, count: 102), excess)
        ]
        for (container, manifest) in malformed {
            XCTAssertThrowsError(try T101Publication.split(container, manifest: manifest)) {
                XCTAssertEqual(($0 as? OperationError)?.code, .verificationFailed)
            }
        }
    }

    func testHTMLRequiresExactlyOneReferencePerAsset() throws {
        let reference = #"<img src="page-1.png">"#
        XCTAssertEqual(String(decoding: try T101Publication.rewrite(reference, directory: "out files", names: ["page-1.png"]),
                              as: UTF8.self), #"<img src="out%20files/page-1.png">"#)
        for markup in ["<html></html>", reference + reference] {
            XCTAssertThrowsError(try T101Publication.rewrite(markup, directory: "out_files", names: ["page-1.png"])) {
                XCTAssertEqual(($0 as? OperationError)?.code, .verificationFailed)
            }
        }
    }

    func testSignedOfficeTextAndXML() async throws {
        let fixture = try await T101HostedFixture.open()
        defer { fixture.remove() }
        // Page 2 is outside the qualified T057 DOCX profile: it must be refused
        // as unsupported content and publish nothing; page 1 repeated is admitted.
        do {
            _ = try await fixture.export(.docx, pages: [1, 0, 1])
            XCTFail("Out-of-profile DOCX page must be refused")
        } catch { XCTAssertEqual((error as? OperationError)?.code, .unsupportedContent) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("out.docx").path))
        for format in [ConversionFormat.docx, .txt, .rtf, .xml] {
            let file = try await extract(fixture, format, pages: format == .docx ? [0, 0] : [1, 0, 1])[0]
            let bytes = try Data(contentsOf: file)
            if format == .docx { XCTAssertEqual(Array(bytes.prefix(2)), [80, 75]) }
            if format == .txt {
                XCTAssertEqual(String(decoding: bytes, as: UTF8.self).components(separatedBy: "\u{000C}")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }, ["Second", "First", "Second"])
            }
            if format == .rtf { XCTAssertTrue(String(decoding: bytes, as: UTF8.self).hasPrefix("{\\rtf")) }
            if format == .xml { XCTAssertTrue(String(decoding: bytes, as: UTF8.self).contains("Second")) }
        }
        XCTAssertEqual(try Data(contentsOf: fixture.source), fixture.bytes)
    }

    func testSignedXLSXAndRuledCSV() async throws {
        let fixture = try await T101HostedFixture.open(table: true, rules: true)
        defer { fixture.remove() }
        let workbook = try await extract(fixture, .xlsx, pages: [0])
        XCTAssertEqual(Array(try Data(contentsOf: workbook[0]).prefix(2)), [80, 75])
        let tables = try await extract(fixture, .csv, pages: [0, 0])
        XCTAssertEqual(tables.map(\.lastPathComponent), ["out-1.csv", "out-2.csv"])
        for file in tables { XCTAssertEqual(try Data(contentsOf: file), Data("Item,Value\r\nCode,007\r\n".utf8)) }
    }

    func testSignedCSVRequiresExactExplicitReview() async throws {
        let fixture = try await T101HostedFixture.open(table: true)
        defer { fixture.remove() }
        let declined = try await fixture.export(.csv, pages: [0], review: { review in
            XCTAssertNotNil(review.table)
            do {
                _ = try await fixture.reader.presentationSnapshot(session: fixture.session.sessionID,
                    revision: fixture.revision, includePDFBytes: false)
            } catch { XCTFail("Separate scheduled read failed during review: \(error)") }
            return false
        })
        XCTAssertTrue(declined.saved.isEmpty)
        XCTAssertEqual(declined.failure, .fidelityRequiresReview)
        XCTAssertNil(declined.failedName)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(fixture.output("out.csv").selectedURL).path))
        let cancelledExport = Task {
            try await fixture.export(.csv, pages: [0], review: { review in
                XCTAssertNotNil(review.table)
                withUnsafeCurrentTask { $0?.cancel() }
                return true
            })
        }
        let cancelled = try await cancelledExport.value
        XCTAssertTrue(cancelled.saved.isEmpty)
        XCTAssertEqual(cancelled.failure, .cancelled)
        XCTAssertNil(cancelled.failedName)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(fixture.output("out.csv").selectedURL).path))
        XCTAssertEqual(try Data(contentsOf: fixture.source), fixture.bytes)
        let files = try await extract(fixture, .csv, pages: [0])
        XCTAssertEqual(try Data(contentsOf: files[0]), Data("Item,Value\r\nCode,007\r\n".utf8))
    }

    func testSignedCSVConsentCannotResumeAfterRevisionChangesDuringReview() async throws {
        let fixture = try await T101HostedFixture.open(table: true)
        defer { fixture.remove() }
        let page = try XCTUnwrap(fixture.session.pageIDs.first)
        let selection = PageSelection(source: .init(sessionID: fixture.session.sessionID, revisionID: fixture.revision),
                                      range: .init(pageIDs: [page]))
        let request = OperationRequest(operationID: UUID(), sessionID: fixture.session.sessionID,
            expectedRevisionID: fixture.revision, command: .pages(command: .rotate(selection: selection, degrees: 90)),
            idempotencyKey: UUID())
        do {
            _ = try await fixture.export(.csv, pages: [0], review: { review in
                guard review.table != nil else { XCTFail("Expected a CSV table under review"); return false }
                do {
                    let result = try await fixture.reader.pages(request)
                    if let failure = result.failure { throw failure }
                    let changed = try XCTUnwrap(result.session?.currentRevisionID)
                    let current = try await fixture.reader.snapshot(session: fixture.session.sessionID)
                    guard changed != fixture.revision, current.currentRevisionID == changed else {
                        XCTFail("The rotation must commit a new revision while the CSV review is open")
                        return false
                    }
                } catch { XCTFail("Revision change failed during review: \(error)"); return false }
                return true
            })
            XCTFail("Expected stale review refusal")
        } catch { XCTAssertEqual((error as? OperationError)?.code, .revisionConflict) }
        let current = try await fixture.reader.snapshot(session: fixture.session.sessionID)
        XCTAssertNotEqual(try XCTUnwrap(current.currentRevisionID), fixture.revision)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("out.csv").path))
        XCTAssertEqual(try Data(contentsOf: fixture.source), fixture.bytes)
    }

    func testSignedPNGOrderRepeatsAndMultipageTIFF() async throws {
        let fixture = try await T101HostedFixture.open()
        defer { fixture.remove() }
        let png = try await extract(fixture, .png, pages: [1, 0, 1])
        XCTAssertEqual(png.map(\.lastPathComponent), ["out-1.png", "out-2.png", "out-3.png"])
        XCTAssertEqual(try png.map { file in
            let image = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil))
            return try XCTUnwrap(CGImageSourceCreateImageAtIndex(image, 0, nil)).width
        }, [900, 720, 900])
        let tiff = try await extract(fixture, .tiff, pages: [1, 0, 1], multipage: true)
        XCTAssertEqual(tiff.map(\.lastPathComponent), ["out.tiff"])
        let image = try XCTUnwrap(CGImageSourceCreateWithURL(tiff[0] as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(image), 3)
    }

    func testSignedHTMLFidelityAndExclusiveFolder() async throws {
        let fixture = try await T101HostedFixture.open()
        defer { fixture.remove() }
        let result = try await fixture.export(.html, pages: [0], review: { review in
            XCTAssertTrue(review.fidelity.contains { $0.state != .observed })
            return false
        })
        XCTAssertEqual(result.failure, .fidelityRequiresReview)
        let folder = try XCTUnwrap(fixture.output("out_files").selectedURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let collision = try await fixture.export(.html, pages: [0])
        XCTAssertEqual(collision.failure, .nameCollision)
        XCTAssertEqual(collision.failedName, "out_files")
        XCTAssertTrue(collision.saved.isEmpty)
        XCTAssertNil(collision.htmlFolderResidue)
        try FileManager.default.removeItem(at: folder)
        let files = try await extract(fixture, .html, pages: [0])
        XCTAssertEqual(files.map(\.lastPathComponent), ["out.html", "page-1.png"])
        XCTAssertTrue(try String(contentsOf: files[0], encoding: .utf8).contains("src=\"out_files/page-1.png\""))
        XCTAssertEqual(files[1].deletingLastPathComponent().standardizedFileURL.path, folder.standardizedFileURL.path)
    }

    func testSignedHTMLMarkupCollisionRefusesBeforeCreatingFolder() async throws {
        let fixture = try await T101HostedFixture.open()
        defer { fixture.remove() }
        let markup = try XCTUnwrap(fixture.output("out.html").selectedURL)
        let folder = try XCTUnwrap(fixture.output("out_files").selectedURL)
        let sentinel = Data("existing HTML".utf8)
        try sentinel.write(to: markup)
        let outcome = try await fixture.export(.html, pages: [0])
        XCTAssertEqual(outcome.failure, .nameCollision)
        XCTAssertEqual(outcome.failedName, "out.html")
        XCTAssertTrue(outcome.saved.isEmpty)
        XCTAssertNil(outcome.cleanupWarning)
        XCTAssertNil(outcome.htmlFolderResidue)
        XCTAssertEqual(try Data(contentsOf: markup), sentinel)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertEqual(try Data(contentsOf: fixture.source), fixture.bytes)
    }

    func testSignedHTMLSymlinkDestinationParentRefusesBeforeCreatingFolder() async throws {
        let fixture = try await T101HostedFixture.open()
        defer { fixture.remove() }
        let actual = fixture.root.appendingPathComponent("actual", isDirectory: true)
        let alias = fixture.root.appendingPathComponent("alias", isDirectory: true)
        try FileManager.default.createDirectory(at: actual, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: actual)
        let destination = FileAccessSelection(id: UUID(), selectedURL: alias.appendingPathComponent("out.html"),
                                              role: .outputWrite)
        var controls = ExportControls()
        controls.format = .html
        let outcome = try await ConversionCoordinator(reader: fixture.reader).export(fixture.session.sessionID,
            revision: fixture.revision, pages: [0], options: controls.options(), destination: destination,
            review: { _ in true })
        let refusal = try XCTUnwrap(outcome.failure)
        XCTAssertTrue([OperationErrorCode.nameCollision, .destinationUnavailable, .permissionDenied].contains(refusal))
        XCTAssertTrue(outcome.saved.isEmpty)
        XCTAssertNil(outcome.cleanupWarning)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: actual.path).isEmpty)
        XCTAssertEqual(try Data(contentsOf: fixture.source), fixture.bytes)
    }

    func testSignedSecondSiblingCollisionAndCancellation() async throws {
        let fixture = try await T101HostedFixture.open()
        defer { fixture.remove() }
        let collision = try XCTUnwrap(fixture.output("out-2.png").selectedURL)
        let sentinel = Data("existing".utf8)
        try sentinel.write(to: collision)
        let result = try await fixture.export(.png, pages: [0, 1, 0])
        attach(result.saved)
        XCTAssertEqual(result.saved.map(\.lastPathComponent), ["out-1.png"])
        XCTAssertEqual(result.failedName, "out-2.png")
        XCTAssertEqual(result.failure, .nameCollision)
        XCTAssertEqual(try Data(contentsOf: collision), sentinel)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(fixture.output("out-3.png").selectedURL).path))
        var reviewed = false
        let task = Task { try await fixture.export(.html, pages: [0], review: { _ in
            reviewed = true
            withUnsafeCurrentTask { $0?.cancel() }
            return true
        }) }
        let cancelled = try await task.value
        XCTAssertEqual(cancelled.failure, .cancelled)
        XCTAssertTrue(cancelled.saved.isEmpty)
        XCTAssertTrue(reviewed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(fixture.output("out.html").selectedURL).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(fixture.output("out_files").selectedURL).path))
        XCTAssertEqual(try Data(contentsOf: fixture.source), fixture.bytes)
    }

    func testSignedExportKeepsVerifiedCopyWithCleanupWarning() async throws {
        let fixture = try await T101HostedFixture.open()
        defer { fixture.remove() }
        fixture.reader.observeNextStageCleanupForQualification { url in
            do {
                try FileManager.default.removeItem(at: url)
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            } catch { XCTFail("Could not inject cleanup fault: \(error)") }
        }
        let outcome = try await fixture.export(.png, pages: [0])
        let destination = try XCTUnwrap(fixture.output("out.png").selectedURL)
        XCTAssertEqual(outcome.saved.map(\.path), [destination.path])
        XCTAssertNil(outcome.failure)
        XCTAssertNil(outcome.failedName)
        XCTAssertEqual(outcome.cleanupWarning, .recoveryRequired)
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertEqual(try Data(contentsOf: fixture.source), fixture.bytes)
    }

    func testSignedExportCancellationKeepsDurablePrefix() async throws {
        let fixture = try await T101HostedFixture.open(ioObserver: CancelAfterT101Publish())
        defer { fixture.remove() }
        let outcome = try await fixture.export(.png, pages: [0, 1])
        XCTAssertEqual(outcome.saved.map(\.lastPathComponent), ["out-1.png"])
        XCTAssertEqual(outcome.failure, .cancelled)
        XCTAssertEqual(outcome.failedName, "out-2.png")
        XCTAssertNil(outcome.cleanupWarning)
        let published = try XCTUnwrap(outcome.saved.first)
        XCTAssertEqual(Array(try Data(contentsOf: published).prefix(8)), [137, 80, 78, 71, 13, 10, 26, 10])
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("out-2.png").path))
        XCTAssertEqual(try Data(contentsOf: fixture.source), fixture.bytes)
    }

    func testSignedHTMLCancellationAfterFolderInstallDoesNotBlockNextExport() async throws {
        try await verifyInterruptedHTMLExport(.cancelled)
    }

    func testSignedHTMLLateRefusalAfterFolderInstallDoesNotBlockNextExport() async throws {
        try await verifyInterruptedHTMLExport(.destinationUnavailable)
    }

    func testSignedHTMLFolderReplacementBeforeMarkupReportsUncertainResidue() async throws {
        let observer = ReplaceInstalledT101Folder()
        let fixture = try await T101HostedFixture.open(ioObserver: observer)
        defer { fixture.remove() }
        let folder = fixture.root.appendingPathComponent("out_files", isDirectory: true)
        let displaced = fixture.root.appendingPathComponent("displaced_files", isDirectory: true)
        await observer.arm(folder: folder, displaced: displaced)

        let outcome = try await fixture.export(.html, pages: [0])
        XCTAssertEqual(outcome.failure, .recoveryRequired)
        XCTAssertEqual(outcome.failedName, "out.html")
        XCTAssertTrue(outcome.saved.isEmpty)
        XCTAssertEqual(outcome.htmlFolderResidue, .init(name: "out_files", disposition: .possiblyRetained))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("out.html").path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: displaced.path), [])
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("sentinel")), Data("replacement".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["sentinel"])
        XCTAssertTrue(fixture.reader.client.foundationDrained)
        XCTAssertTrue(fixture.reader.cleanupUncertain)
        XCTAssertTrue(try stageNames(fixture).isEmpty)
        XCTAssertEqual(try Data(contentsOf: fixture.source), fixture.bytes)
    }

    func testHTMLUnconfirmedFolderStatusDoesNotClaimIdentity() {
        let outcome = ConversionCoordinator.Outcome(failure: .recoveryRequired,
            htmlFolderResidue: .init(name: "selected_files", disposition: .possiblyRetained))
        let status = ExportViewModel.status(for: outcome)
        XCTAssertTrue(status.contains("‘selected_files’ may remain"))
        XCTAssertTrue(status.contains("current identity is unconfirmed"))
        XCTAssertTrue(status.contains("No export files were verified."))
        XCTAssertTrue(status.contains("Check the selected location in Finder."))
        XCTAssertTrue(status.localizedCaseInsensitiveContains("recovery"))
        XCTAssertFalse(status.contains("Export created"))
        XCTAssertFalse(status.contains("choose a different base name"))
    }

    private func verifyInterruptedHTMLExport(_ failure: OperationErrorCode) async throws {
        let fixture = try await T101HostedFixture.open(ioObserver: InterruptFirstT101Publication(failure))
        defer { fixture.remove() }
        let folder = fixture.root.appendingPathComponent("out_files", isDirectory: true)
        let markup = fixture.root.appendingPathComponent("out.html")
        let outcome = try await fixture.export(.html, pages: [0])
        XCTAssertEqual(outcome.failure, failure)
        XCTAssertEqual(outcome.failedName, "out.html")
        XCTAssertTrue(outcome.saved.isEmpty)
        XCTAssertNil(outcome.cleanupWarning)
        XCTAssertEqual(outcome.htmlFolderResidue, .init(name: "out_files", disposition: .confirmedInstalled))
        XCTAssertTrue(fixture.reader.client.foundationDrained)
        XCTAssertFalse(fixture.reader.cleanupUncertain)
        XCTAssertTrue(try stageNames(fixture).isEmpty)
        let status = ExportViewModel.status(for: outcome)
        XCTAssertTrue(status.contains("No export files were verified."))
        XCTAssertTrue(status.contains("‘out_files’; it may still be in the selected location."))
        XCTAssertTrue(status.contains("Check the selected location in Finder."))
        XCTAssertTrue(status.contains("choose a different base name"))
        XCTAssertFalse(status.contains("Nothing was saved"))
        XCTAssertFalse(status.localizedCaseInsensitiveContains("recovery"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: markup.path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)

        let next = try await fixture.export(.png, pages: [0])
        XCTAssertNil(next.failure)
        XCTAssertEqual(next.saved.map(\.lastPathComponent), ["out.png"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: markup.path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        XCTAssertEqual(try Data(contentsOf: fixture.source), fixture.bytes)
    }

    func testSignedTransferCancellationDrainsBeforeDiscardingStage() async throws {
        let fixture = try await T101HostedFixture.open()
        defer { fixture.remove() }
        let export = try await cancelHeldTransfer(fixture, removeAcknowledgement: false)
        let result = try await export.value
        XCTAssertEqual(result.failure, .cancelled)
        XCTAssertTrue(result.saved.isEmpty)
        XCTAssertTrue(fixture.reader.client.foundationDrained)
        XCTAssertFalse(fixture.reader.cleanupUncertain)
        XCTAssertTrue(try stageNames(fixture).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("out.png").path))
        XCTAssertEqual(try Data(contentsOf: fixture.source), fixture.bytes)
        let next = try await fixture.export(.png, pages: [0])
        XCTAssertEqual(next.saved.count, 1)
    }

    func testSignedTransferCancellationWithoutAcknowledgementRetainsStageAndBlocksWork() async throws {
        let fixture = try await T101HostedFixture.open()
        defer { fixture.remove() }
        let export = try await cancelHeldTransfer(fixture, removeAcknowledgement: true)
        do {
            _ = try await export.value
            XCTFail("Unconfirmed drain must not return clean cancellation")
        } catch let error as OperationError { XCTAssertEqual(error.code, .recoveryRequired) }
        XCTAssertFalse(fixture.reader.client.foundationDrained)
        XCTAssertTrue(fixture.reader.cleanupUncertain)
        XCTAssertEqual(try stageNames(fixture).count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("out.png").path))
        XCTAssertEqual(try Data(contentsOf: fixture.source), fixture.bytes)
        do {
            _ = try await fixture.export(.png, pages: [0])
            XCTFail("Retained stage must block subsequent work")
        } catch let error as OperationError { XCTAssertEqual(error.code, .recoveryRequired) }
        try await fixture.reader.client.recover()
        XCTAssertEqual(try stageNames(fixture).count, 1)
    }

    private func cancelHeldTransfer(_ fixture: T101HostedFixture, removeAcknowledgement: Bool) async throws
        -> Task<ConversionCoordinator.Outcome, any Error> {
        let client = fixture.reader.client
        client.armFoundationForQualification(.afterWrite)
        if removeAcknowledgement {
            client.alterNextFoundationReplyForQualification { bytes in
                var document = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
                XCTAssertNotNil(document.removeValue(forKey: "cleanup"))
                return try JSONSerialization.data(withJSONObject: document)
            }
        }
        let export = Task { try await fixture.export(.png, pages: [0]) }
        for _ in 0..<400 {
            if let operation = client.activeT101OperationForQualification,
               let observation = try? await client.controlFoundationForQualification(operation, action: "observe"),
               observation.phase == .writeHeld {
                export.cancel()
                return export
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        export.cancel()
        _ = await export.result
        throw OperationError(code: .verificationFailed)
    }

    private func stageNames(_ fixture: T101HostedFixture) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: fixture.reader.workspaceURL.path)
            .filter { $0.hasPrefix("reader-stage-") }
    }

    private func extract(_ fixture: T101HostedFixture, _ format: ConversionFormat, pages: [Int],
                         multipage: Bool = false) async throws -> [URL] {
        let outcome = try await fixture.export(format, pages: pages, multipage: multipage)
        attach(outcome.saved)
        XCTAssertNil(outcome.failure)
        guard !outcome.saved.isEmpty else { throw OperationError(code: .verificationFailed) }
        return outcome.saved
    }

    private func attach(_ files: [URL]) {
        for file in files {
            let attachment = XCTAttachment(contentsOfFile: file)
            attachment.name = file.lastPathComponent
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
}

private nonisolated struct CancelAfterT101Publish: FileAccessIOObserver {
    func reached(_ checkpoint: FileAccessIOCheckpoint, operationID: UUID) async throws {
        if checkpoint == .afterAtomicPublishBeforeReceipt { withUnsafeCurrentTask { $0?.cancel() } }
    }
}

private actor ReplaceInstalledT101Folder: FileAccessIOObserver {
    private var target: (folder: URL, displaced: URL)?

    func arm(folder: URL, displaced: URL) {
        target = (folder, displaced)
    }

    func reached(_ checkpoint: FileAccessIOCheckpoint, operationID: UUID) async throws {
        guard checkpoint == .beforeAtomicPublish, let (folder, displaced) = target else { return }
        target = nil
        let files = FileManager.default
        try files.moveItem(at: folder, to: displaced)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("replacement".utf8).write(to: folder.appendingPathComponent("sentinel"), options: .withoutOverwriting)
    }
}

private actor InterruptFirstT101Publication: FileAccessIOObserver {
    private var failure: OperationErrorCode?

    init(_ failure: OperationErrorCode) { self.failure = failure }

    func reached(_ checkpoint: FileAccessIOCheckpoint, operationID: UUID) async throws {
        guard checkpoint == .beforeAtomicPublish, let failure else { return }
        self.failure = nil
        if failure == .cancelled { withUnsafeCurrentTask { $0?.cancel() } }
        else { throw OperationError(code: failure) }
    }
}

@MainActor struct T101HostedFixture {
    let root: URL
    let source: URL
    let bytes: Data
    let reader: ReaderDocumentService
    let session: DocumentSession
    let revision: RevisionID

    static func open(table: Bool = false, rules: Bool = false,
                     ioObserver: any FileAccessIOObserver = FileAccessNoopIOObserver()) async throws -> Self {
        // Same physical-path mapping as the T063 fixture: Foundation may keep
        // the /var spelling, which the no-symlink workspace admission refuses.
        let tempPath = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
        let physicalPath = tempPath.hasPrefix("/var/") ? "/private" + tempPath : tempPath
        let root = URL(fileURLWithPath: physicalPath, isDirectory: true)
            .appendingPathComponent("T101-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        do {
            let source = root.appendingPathComponent("selected.pdf")
            let bytes = pdf(table: table, rules: rules)
            try bytes.write(to: source)
            let work = root.appendingPathComponent("store", isDirectory: true)
            let reader = try ReaderDocumentService(store: SessionStore(rootURL: work), workspaceURL: work,
                                                   client: DocumentWorkerClient(), ioObserver: ioObserver)
            let session = try await reader.open(.init(id: UUID(), selectedURL: source, role: .sourceRead))
            return Self(root: root, source: source, bytes: bytes, reader: reader, session: session,
                        revision: try XCTUnwrap(session.currentRevisionID))
        } catch { try? FileManager.default.removeItem(at: root); throw error }
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    func output(_ name: String) -> FileAccessSelection {
        .init(id: UUID(), selectedURL: root.appendingPathComponent(name), role: .outputWrite)
    }

    func export(_ format: ConversionFormat, pages: [Int], multipage: Bool = false,
                review: @escaping ConversionCoordinator.Review = { _ in true }) async throws -> ConversionCoordinator.Outcome {
        var controls = ExportControls()
        controls.format = format
        controls.multipage = multipage
        return try await ConversionCoordinator(reader: reader).export(session.sessionID, revision: revision,
            pages: pages, options: controls.options(), destination: output("out.\(format.rawValue)"), review: review)
    }

    private static func pdf(table: Bool, rules: Bool) -> Data {
        var content = ""
        if rules {
            for ordinate in [250, 290, 330] { content += "40 \(ordinate) m\n240 \(ordinate) l\nS\n" }
            for abscissa in [40, 140, 240] { content += "\(abscissa) 250 m\n\(abscissa) 330 l\nS\n" }
        }
        let labels = table ? ["Item", "Value", "Code", "007"] : ["First"]
        for (index, label) in labels.enumerated() {
            content += "BT\n/F1 12 Tf\n1 0 0 1 \(55 + index % 2 * 100) \(307 - index / 2 * 40) Tm\n(\(label)) Tj\nET\n"
        }
        func stream(_ text: String) -> String { "<< /Length \(text.utf8.count) >>\nstream\n\(text)endstream" }
        func page(_ width: Int, _ streamID: Int) -> String {
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(width) 400] /Resources << /Font << /F1 5 0 R >> >> /Contents \(streamID) 0 R >>"
        }
        var objects = ["<< /Type /Catalog /Pages 2 0 R >>",
                       table ? "<< /Type /Pages /Count 1 /Kids [3 0 R] >>" : "<< /Type /Pages /Count 2 /Kids [3 0 R 6 0 R] >>",
                       page(360, 4), stream(content), "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"]
        if !table { objects += [page(450, 7), stream("BT /F1 12 Tf 55 307 Td (Second) Tj ET\n")] }
        var bytes = Data("%PDF-1.4\n".utf8)
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(bytes.count)
            bytes.append(contentsOf: "\(index + 1) 0 obj\n\(object)\nendobj\n".utf8)
        }
        let xref = bytes.count
        bytes.append(contentsOf: "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8)
        for offset in offsets { bytes.append(contentsOf: String(format: "%010d 00000 n \n", offset).utf8) }
        bytes.append(contentsOf: "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8)
        return bytes
    }
}
