import CryptoKit
import Darwin
import Foundation
import Security
import XCTest
@testable import LDUPdf

// Source-prepared, NOT EXECUTED. No test calls SystemBrowserHandoff.open.
@MainActor final class LocalBoundaryTests: XCTestCase {
    func testExplicitDisclosedHTTPSHandoffPreservesExactTarget() async throws {
        let target = "https://example.invalid/guide?q=one%20two&lang=fr#part"
        let browser = T022RecordingBrowser(), sink = T022Diagnostics()
        let policy = LocalBoundaryPolicy(browser: browser, diagnostics: sink)
        let outcome = try await policy.handle(.webLink(target: target), activation: .userActivated,
            disclosure: .externalBrowserAccepted, operationID: UUID())
        XCTAssertEqual(outcome, .browserHandoffAccepted)
        XCTAssertEqual(browser.targets.map(\.absoluteString), [target])
        XCTAssertEqual(browser.mainThreadObservations, [true])
        let records = await sink.records()
        XCTAssertTrue(records.isEmpty)
    }

    func testExplicitDisclosedHTTPHandoffIsAllowed() async throws {
        let browser = T022RecordingBrowser(), sink = T022Diagnostics()
        let policy = LocalBoundaryPolicy(browser: browser, diagnostics: sink)
        let target = "http://example.invalid/guide"
        let result = try await policy.handle(.webLink(target: target), activation: .userActivated,
            disclosure: .externalBrowserAccepted, operationID: UUID())
        XCTAssertEqual(result, .browserHandoffAccepted)
        XCTAssertEqual(browser.targets.map(\.absoluteString), [target])
    }

    func testAutomaticWebLinkIsDeniedEvenWithDisclosure() async {
        await assertDenied(.webLink(target: "https://example.invalid/"), activation: .automatic,
            disclosure: .externalBrowserAccepted, code: .permissionDenied)
    }

    func testUserActivationWithoutDisclosureIsDenied() async {
        await assertDenied(.webLink(target: "https://example.invalid/"), disclosure: .notShown,
            code: .permissionDenied)
    }

    func testCancelledActivationReportsCancellation() async {
        await assertDenied(.webLink(target: "https://example.invalid/"), activation: .cancelled,
            code: .cancelled)
    }

    func testCancelledDisclosureReportsCancellation() async {
        await assertDenied(.webLink(target: "https://example.invalid/"), disclosure: .cancelled,
            code: .cancelled)
    }

    func testCancelledTaskNeverCallsBrowser() async {
        let work = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            await self.assertDenied(.webLink(target: "https://example.invalid/"), code: .cancelled)
        }
        await work.value
    }

    func testUnsafeSchemesAreDeniedEvenWithExplicitConsent() async {
        for target in ["file:///private/tmp/T022_PRIVATE.pdf", "javascript:alert(1)",
                       "data:application/pdf;base64,JVBERi0=", "launch:Calculator", "mailto:test@example.invalid",
                       "ftp://example.invalid/file", "smb://example.invalid/share", "about:blank"] {
            await assertDenied(.webLink(target: target), code: .unsupportedContent)
        }
    }

    func testMalformedAndRelativeTargetsAreDeniedWithoutNormalization() async {
        for target in ["", "/relative", "//example.invalid/path", "https:relative", "http:///path",
                       "https://", " https://example.invalid/", "https://example.invalid/ ",
                       "https://example.invalid/\nsecret", "https://example.invalid/\u{0000}secret",
                       "https://example.invalid:65536/", "https://example.invalid:0/"] {
            await assertDenied(.webLink(target: target), code: .unsupportedContent)
        }
    }

    func testCredentialAndEncodedControlTargetsAreDenied() async {
        for target in ["https://user:secret@example.invalid/", "https://user@example.invalid/",
                       "https://example.invalid/%00x", "https://example.invalid/?q=%0d%0aHeader:value",
                       "https://example.invalid/%5cfile", "https://example.invalid\\@other.invalid/"] {
            await assertDenied(.webLink(target: target), code: .unsupportedContent)
        }
    }

    func testActiveContentCannotUseBrowserConsentAsAuthority() async {
        let forbidden: [LocalBoundaryAction] = [.javaScript, .launch, .automaticAttachment, .remoteResource]
        for action in forbidden { await assertDenied(action, code: .unsupportedContent) }
    }

    func testEveryDocumentDataCategoryIsDeniedForAppManagedTransmission() async {
        // Consent is for a system-browser link, never an app upload exception.
        for kind in LocalBoundaryDocumentDataKind.allCases {
            await assertDenied(.appManagedDocumentTransmission(kind), code: .permissionDenied)
        }
    }

    func testNonDocumentNetworkingRemainsEligibleWithoutDocumentPayloadOrBrowser() async throws {
        let browser = T022RecordingBrowser(), sink = T022Diagnostics()
        let policy = LocalBoundaryPolicy(browser: browser, diagnostics: sink)
        let result = try await policy.handle(.nonDocumentServiceEligibility, activation: .automatic,
            disclosure: .notShown, operationID: UUID())
        XCTAssertEqual(result, .nonDocumentServicePermitted)
        XCTAssertTrue(browser.targets.isEmpty)
        let records = await sink.records()
        XCTAssertTrue(records.isEmpty)
        // The action has no associated String/Data/URL/request or payload label.
        XCTAssertTrue(Mirror(reflecting: LocalBoundaryAction.nonDocumentServiceEligibility).children.isEmpty)
    }

    func testBrowserRefusalIsAnErrorRatherThanCompletedHandoff() async {
        let browser = T022RecordingBrowser(), sink = T022Diagnostics(), id = UUID()
        browser.accepts = false
        let policy = LocalBoundaryPolicy(browser: browser, diagnostics: sink)
        do {
            _ = try await policy.handle(.webLink(target: "https://example.invalid/"), activation: .userActivated,
                disclosure: .externalBrowserAccepted, operationID: id)
            XCTFail("Refused browser handoff reported success")
        } catch { XCTAssertEqual((error as? OperationError)?.code, .providerUnavailable) }
        XCTAssertEqual(browser.targets.count, 1)
        let records = await sink.records()
        XCTAssertEqual(records, [RedactedDiagnostic(operationID: id, code: .providerUnavailable)])
    }

    func testBrowserErrorProducesOnlyRedactedDiagnostic() async throws {
        let browser = T022RecordingBrowser(), sink = T022Diagnostics(), id = UUID()
        browser.failure = NSError(domain: "T022_PRIVATE_DOMAIN", code: 4, userInfo: [
            NSLocalizedDescriptionKey: "T022_PRIVATE_TEXT", NSFilePathErrorKey: "/T022_PRIVATE_PATH/document.pdf",
            NSURLErrorKey: URL(string: "https://example.invalid/T022_PRIVATE_NAME")!
        ])
        let policy = LocalBoundaryPolicy(browser: browser, diagnostics: sink)
        do {
            _ = try await policy.handle(.webLink(target: "https://example.invalid/T022_PRIVATE_NAME"),
                activation: .userActivated, disclosure: .externalBrowserAccepted, operationID: id)
            XCTFail("Browser failure reported success")
        } catch { XCTAssertEqual((error as? OperationError)?.code, .providerUnavailable) }
        XCTAssertEqual(browser.targets.count, 1)
        let records = await sink.records()
        XCTAssertEqual(records, [RedactedDiagnostic(operationID: id, code: .providerUnavailable)])
        try T022Check.redacted(records, absent: ["T022_PRIVATE", "example.invalid", "https://", "document.pdf"])
    }

    func testUnsafePrivateFileTargetIsNeverRetainedInDiagnostic() async throws {
        let browser = T022RecordingBrowser(), sink = T022Diagnostics(), id = UUID()
        let policy = LocalBoundaryPolicy(browser: browser, diagnostics: sink)
        do {
            _ = try await policy.handle(.webLink(target: "file:///T022_PRIVATE_PATH/T022_PRIVATE_NAME.pdf"),
                activation: .userActivated, disclosure: .externalBrowserAccepted, operationID: id)
            XCTFail("Private file target accepted")
        } catch { XCTAssertEqual((error as? OperationError)?.code, .unsupportedContent) }
        XCTAssertTrue(browser.targets.isEmpty)
        let records = await sink.records()
        XCTAssertEqual(records, [RedactedDiagnostic(operationID: id, code: .unsupportedContent)])
        try T022Check.redacted(records, absent: ["T022_PRIVATE", "file:", ".pdf"])
    }

    func testExistingRedactedDiagnosticDropsUnderlyingContentAndNestedErrors() throws {
        let nested = NSError(domain: "T022_PRIVATE_NESTED", code: 2,
            userInfo: [NSLocalizedDescriptionKey: "T022_PRIVATE_DERIVED_TEXT"])
        let underlying = NSError(domain: "T022_PRIVATE_DOMAIN", code: 1, userInfo: [
            NSFilePathErrorKey: "/T022_PRIVATE_PATH/T022_PRIVATE_NAME.pdf",
            NSLocalizedDescriptionKey: "T022_PRIVATE_ANNOTATION",
            NSUnderlyingErrorKey: nested,
            "thumbnail": Data("T022_PRIVATE_THUMBNAIL".utf8)
        ])
        let id = UUID()
        let record = try RedactedDiagnostic.make(operationID: id, code: .permissionDenied, underlyingError: underlying)
        XCTAssertEqual(record, RedactedDiagnostic(operationID: id, code: .permissionDenied))
        try T022Check.redacted([record], absent: ["T022_PRIVATE", "thumbnail", "underlying", ".pdf"])
    }

    func testExistingDiagnosticSchemaHasOnlyCorrelationAndClosedCode() throws {
        let record = try RedactedDiagnostic.make(operationID: UUID(), code: .recoveryRequired, underlyingError: nil)
        let bytes = try JSONEncoder().encode(record)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertEqual(Set(object.keys), Set(["operationID", "code"]))
        XCTAssertEqual(object["code"] as? String, OperationErrorCode.recoveryRequired.rawValue)
        XCTAssertEqual(try JSONDecoder().decode(RedactedDiagnostic.self, from: bytes), record)
    }

    private func assertDenied(_ action: LocalBoundaryAction,
                              activation: LocalBoundaryActivation = .userActivated,
                              disclosure: LocalBoundaryDisclosure = .externalBrowserAccepted,
                              code: OperationErrorCode,
                              file: StaticString = #filePath, line: UInt = #line) async {
        let browser = T022RecordingBrowser(), sink = T022Diagnostics(), id = UUID()
        let policy = LocalBoundaryPolicy(browser: browser, diagnostics: sink)
        do {
            _ = try await policy.handle(action, activation: activation, disclosure: disclosure, operationID: id)
            XCTFail("Forbidden action returned success", file: file, line: line)
        } catch { XCTAssertEqual((error as? OperationError)?.code, code, file: file, line: line) }
        XCTAssertTrue(browser.targets.isEmpty, "Denied action reached browser", file: file, line: line)
        let records = await sink.records()
        XCTAssertEqual(records, [RedactedDiagnostic(operationID: id, code: code)], file: file, line: line)
    }
}

// Real, bounded, synthetic filesystem scenarios. Production I/O must remain off MainActor.
nonisolated final class LocalBoundaryWorkspaceTests: XCTestCase {
    func testNamespaceReplacementCannotRedirectSubsequentPrivateWrites() async throws {
        let f = try fixture(), sink = T022Diagnostics()
        for useSymlink in [false, true] {
            let workspace = try await PrivateWorkspace.create(operationID: UUID(), under: f.parent, diagnostics: sink)
            let directory = try await workspace.directoryURL()
            let detached = f.parent.appendingPathComponent("detached-" + UUID().uuidString, isDirectory: true)
            XCTAssertEqual(rename(directory.path, detached.path), 0)
            if useSymlink { XCTAssertEqual(symlink(f.controls.path, directory.path), 0) }
            else { try T022Check.makeDirectory(directory) }
            let before = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
            try await T022Check.error(.recoveryRequired) { _ = try await workspace.write(f.privateBytes, as: .derivedText) }
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted(), before)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: detached.path), [])
            try f.assertControls()
        }
    }

    func testCreatesFreshPrivateOperationDirectoryWithoutChangingParent() async throws {
        let f = try fixture(), sink = T022Diagnostics()
        let workspace = try await PrivateWorkspace.create(operationID: UUID(), under: f.parent, diagnostics: sink)
        let directory = try await workspace.directoryURL()
        XCTAssertEqual(directory.deletingLastPathComponent().standardizedFileURL, f.parent.standardizedFileURL)
        XCTAssertNotEqual(directory, f.parent)
        try T022Check.privateItem(directory, kind: mode_t(S_IFDIR), permissions: 0o700)
        try f.assertControls()
    }

    func testAllArtifactSlotsArePrivateRegularSingleLinkFiles() async throws {
        let f = try fixture(), sink = T022Diagnostics()
        let workspace = try await PrivateWorkspace.create(operationID: UUID(), under: f.parent, diagnostics: sink)
        let directory = try await workspace.directoryURL()
        var urls = Set<URL>()
        for artifact in PrivateWorkspaceArtifact.allCases {
            let url = try await workspace.write(f.privateBytes, as: artifact)
            XCTAssertEqual(url.deletingLastPathComponent().standardizedFileURL, directory.standardizedFileURL)
            try T022Check.privateItem(url, kind: mode_t(S_IFREG), permissions: 0o600)
            XCTAssertEqual(try Data(contentsOf: url), f.privateBytes)
            urls.insert(url)
        }
        XCTAssertEqual(urls.count, PrivateWorkspaceArtifact.allCases.count)
        try f.assertControls()
    }

    func testCompletedCleanupRemovesActualOwnedFilesAndKeepsUnselectedControls() async throws {
        try await exerciseCleanup(.completed)
    }

    func testCancelledCleanupRemovesActualOwnedFilesAndReportsCancelled() async throws {
        try await exerciseCleanup(.cancelled)
    }

    func testFailedCleanupRemovesActualOwnedFilesAndKeepsFailedDisposition() async throws {
        try await exerciseCleanup(.failed)
    }

    func testRequiredCleanupRunsEvenWhenCallingTaskIsCancelled() async throws {
        let f = try fixture(), sink = T022Diagnostics(), id = UUID()
        let workspace = try await PrivateWorkspace.create(operationID: id, under: f.parent, diagnostics: sink)
        let url = try await workspace.write(f.privateBytes, as: .candidate)
        let directory = try await workspace.directoryURL()
        let work = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await workspace.finish(after: .cancelled)
        }
        let receipt = try await work.value
        XCTAssertEqual(receipt, PrivateWorkspaceCleanupReceipt(operationID: id, terminal: .cancelled, removedArtifactCount: 1))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        try f.assertControls()
    }

    func testCancelledCreateDoesNotCreateAnyDirectory() async throws {
        let f = try fixture(), sink = T022Diagnostics()
        let before = try f.parentEntries()
        let work = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await T022Check.error(.cancelled) {
                _ = try await PrivateWorkspace.create(operationID: UUID(), under: f.parent, diagnostics: sink)
            }
        }
        try await work.value
        XCTAssertEqual(try f.parentEntries(), before)
        try f.assertControls()
    }

    func testCancelledWriteLeavesNoArtifact() async throws {
        let f = try fixture(), sink = T022Diagnostics()
        let workspace = try await PrivateWorkspace.create(operationID: UUID(), under: f.parent, diagnostics: sink)
        let directory = try await workspace.directoryURL()
        let work = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await T022Check.error(.cancelled) { _ = try await workspace.write(f.privateBytes, as: .candidate) }
        }
        try await work.value
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
        try f.assertControls()
    }

    func testDuplicateArtifactWriteRefusesReplacementAndKeepsOriginalBytes() async throws {
        let f = try fixture(), sink = T022Diagnostics()
        let workspace = try await PrivateWorkspace.create(operationID: UUID(), under: f.parent, diagnostics: sink)
        let url = try await workspace.write(f.privateBytes, as: .candidate)
        try await T022Check.error(.nameCollision) { _ = try await workspace.write(Data("other".utf8), as: .candidate) }
        XCTAssertEqual(try Data(contentsOf: url), f.privateBytes)
        try f.assertControls()
    }

    func testRepeatedCleanupCannotDeleteAReplacementAtTheOldLocation() async throws {
        let f = try fixture(), sink = T022Diagnostics()
        let workspace = try await PrivateWorkspace.create(operationID: UUID(), under: f.parent, diagnostics: sink)
        let directory = try await workspace.directoryURL()
        _ = try await workspace.write(f.privateBytes, as: .candidate)
        let first = try await workspace.finish(after: .completed)
        try T022Check.makeDirectory(directory)
        let replacement = directory.appendingPathComponent("unselected")
        try T022Check.writeControl(f.originalBytes, to: replacement)
        let second = try await workspace.finish(after: .completed)
        XCTAssertEqual(second, first)
        XCTAssertEqual(try Data(contentsOf: replacement), f.originalBytes)
        try f.assertControls()
    }

    func testNonPrivateParentIsRefusedWithoutTighteningItsPermissions() async throws {
        let f = try fixture(), sink = T022Diagnostics()
        XCTAssertEqual(chmod(f.parent.path, 0o755), 0)
        defer { XCTAssertEqual(chmod(f.parent.path, 0o700), 0) }
        let before = try f.parentEntries()
        try await T022Check.error(.permissionDenied) {
            _ = try await PrivateWorkspace.create(operationID: UUID(), under: f.parent, diagnostics: sink)
        }
        XCTAssertEqual(try T022Check.status(f.parent).st_mode & 0o777, 0o755)
        XCTAssertEqual(try f.parentEntries(), before)
        try f.assertControls()
    }

    func testReadOnlyPrivateParentReportsCreationFailureWithoutArtifacts() async throws {
        let f = try fixture(), sink = T022Diagnostics()
        XCTAssertEqual(chmod(f.parent.path, 0o500), 0)
        defer { XCTAssertEqual(chmod(f.parent.path, 0o700), 0) }
        try await T022Check.error(.permissionDenied) {
            _ = try await PrivateWorkspace.create(operationID: UUID(), under: f.parent, diagnostics: sink)
        }
        XCTAssertEqual(try f.parentEntries(), [])
        try f.assertControls()
    }

    func testFileCannotBeUsedAsWorkspaceParent() async throws {
        let f = try fixture(), sink = T022Diagnostics()
        try await T022Check.error(.permissionDenied) {
            _ = try await PrivateWorkspace.create(operationID: UUID(), under: f.original, diagnostics: sink)
        }
        try f.assertControls()
    }

    func testNonFileAndRemoteFileParentsAreRejectedBeforeAccess() async throws {
        let f = try fixture(), sink = T022Diagnostics()
        for raw in ["https://example.invalid/private", "smb://example.invalid/private", "file://remote.invalid/private"] {
            let url = try XCTUnwrap(URL(string: raw))
            try await T022Check.error(.permissionDenied) {
                _ = try await PrivateWorkspace.create(operationID: UUID(), under: url, diagnostics: sink)
            }
        }
        XCTAssertEqual(try f.parentEntries(), [])
        try f.assertControls()
    }

    func testTraversalParentIsRejectedWithoutNormalizingAuthority() async throws {
        let f = try fixture(), sink = T022Diagnostics()
        let traversal = try XCTUnwrap(URL(string: f.parent.absoluteString + "../parent/"))
        XCTAssertTrue(traversal.absoluteString.contains("/../"), "Fixture must retain traversal")
        try await T022Check.error(.permissionDenied) {
            _ = try await PrivateWorkspace.create(operationID: UUID(), under: traversal, diagnostics: sink)
        }
        XCTAssertEqual(try f.parentEntries(), [])
        try f.assertControls()
    }

    func testSymlinkParentIsNotFollowed() async throws {
        let f = try fixture(), sink = T022Diagnostics()
        let alias = f.root.appendingPathComponent("parent-link", isDirectory: true)
        XCTAssertEqual(symlink(f.parent.path, alias.path), 0)
        try await T022Check.error(.permissionDenied) {
            _ = try await PrivateWorkspace.create(operationID: UUID(), under: alias, diagnostics: sink)
        }
        XCTAssertEqual(try f.parentEntries(), [])
        XCTAssertEqual(try T022Check.status(alias).st_mode & mode_t(S_IFMT), mode_t(S_IFLNK))
        try f.assertControls()
    }

    func testAncestorSymlinkIsNotFollowed() async throws {
        let f = try fixture(), sink = T022Diagnostics()
        let nested = f.parent.appendingPathComponent("nested", isDirectory: true)
        try T022Check.makeDirectory(nested)
        let alias = f.root.appendingPathComponent("ancestor-link", isDirectory: true)
        XCTAssertEqual(symlink(f.parent.path, alias.path), 0)
        let throughAlias = alias.appendingPathComponent("nested", isDirectory: true)
        try await T022Check.error(.permissionDenied) {
            _ = try await PrivateWorkspace.create(operationID: UUID(), under: throughAlias, diagnostics: sink)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: nested.path), [])
        try f.assertControls()
    }

    func testParentIdentityReplacementPreventsCleanupOfEitherNamespace() async throws {
        let f = try fixture(), sink = T022Diagnostics()
        let workspace = try await PrivateWorkspace.create(operationID: UUID(), under: f.parent, diagnostics: sink)
        let directory = try await workspace.directoryURL()
        let url = try await workspace.write(f.privateBytes, as: .candidate)
        let moved = f.root.appendingPathComponent("detached-parent", isDirectory: true)
        XCTAssertEqual(rename(f.parent.path, moved.path), 0)
        try T022Check.makeDirectory(f.parent)
        let replacementDirectory = f.parent.appendingPathComponent(directory.lastPathComponent, isDirectory: true)
        try T022Check.makeDirectory(replacementDirectory)
        let replacementFile = replacementDirectory.appendingPathComponent(url.lastPathComponent)
        try T022Check.writeControl(f.originalBytes, to: replacementFile)
        try await T022Check.error(.recoveryRequired) { _ = try await workspace.finish(after: .cancelled) }
        XCTAssertEqual(try Data(contentsOf: replacementFile), f.originalBytes)
        XCTAssertEqual(try Data(contentsOf: moved.appendingPathComponent(directory.lastPathComponent)
            .appendingPathComponent(url.lastPathComponent)), f.privateBytes)
        try f.assertControls()
    }

    func testOperationDirectoryIdentityReplacementIsNotDeleted() async throws {
        let f = try fixture(), sink = T022Diagnostics()
        let workspace = try await PrivateWorkspace.create(operationID: UUID(), under: f.parent, diagnostics: sink)
        let directory = try await workspace.directoryURL()
        let url = try await workspace.write(f.privateBytes, as: .candidate)
        let moved = f.parent.appendingPathComponent("detached-operation", isDirectory: true)
        XCTAssertEqual(rename(directory.path, moved.path), 0)
        try T022Check.makeDirectory(directory)
        let replacement = directory.appendingPathComponent(url.lastPathComponent)
        try T022Check.writeControl(f.originalBytes, to: replacement)
        try await T022Check.error(.recoveryRequired) { _ = try await workspace.finish(after: .failed) }
        XCTAssertEqual(try Data(contentsOf: replacement), f.originalBytes)
        XCTAssertEqual(try Data(contentsOf: moved.appendingPathComponent(url.lastPathComponent)), f.privateBytes)
        try f.assertControls()
    }

    func testOperationDirectorySymlinkReplacementIsNeverFollowed() async throws {
        let f = try fixture(), sink = T022Diagnostics()
        let workspace = try await PrivateWorkspace.create(operationID: UUID(), under: f.parent, diagnostics: sink)
        let directory = try await workspace.directoryURL()
        _ = try await workspace.write(f.privateBytes, as: .candidate)
        let moved = f.parent.appendingPathComponent("detached-operation", isDirectory: true)
        XCTAssertEqual(rename(directory.path, moved.path), 0)
        XCTAssertEqual(symlink(f.controls.path, directory.path), 0)
        try await T022Check.error(.recoveryRequired) { _ = try await workspace.finish(after: .failed) }
        XCTAssertEqual(try T022Check.status(directory).st_mode & mode_t(S_IFMT), mode_t(S_IFLNK))
        try f.assertControls()
    }

    func testArtifactSymlinkReplacementRefusesCleanupBeforeDeletingOtherOwnedFiles() async throws {
        let f = try fixture(), sink = T022Diagnostics()
        let workspace = try await PrivateWorkspace.create(operationID: UUID(), under: f.parent, diagnostics: sink)
        let url = try await workspace.write(f.privateBytes, as: .candidate)
        let other = try await workspace.write(f.privateBytes, as: .thumbnail)
        XCTAssertEqual(unlink(url.path), 0)
        XCTAssertEqual(symlink(f.original.path, url.path), 0)
        try await T022Check.error(.recoveryRequired) { _ = try await workspace.finish(after: .cancelled) }
        XCTAssertEqual(try T022Check.status(url).st_mode & mode_t(S_IFMT), mode_t(S_IFLNK))
        XCTAssertEqual(try Data(contentsOf: other), f.privateBytes)
        try f.assertControls()
    }

    func testHardlinkedOriginalIsNotUnlinkedByCleanup() async throws {
        let f = try fixture(), sink = T022Diagnostics()
        let workspace = try await PrivateWorkspace.create(operationID: UUID(), under: f.parent, diagnostics: sink)
        let url = try await workspace.write(f.privateBytes, as: .candidate)
        XCTAssertEqual(unlink(url.path), 0)
        XCTAssertEqual(link(f.original.path, url.path), 0)
        try await T022Check.error(.recoveryRequired) { _ = try await workspace.finish(after: .failed) }
        XCTAssertEqual(try T022Check.status(f.original).st_nlink, 2)
        XCTAssertEqual(try Data(contentsOf: url), f.originalBytes)
        try f.assertControls()
    }

    func testOwnedFileWithExternalHardlinkIsNotUnlinked() async throws {
        let f = try fixture(), sink = T022Diagnostics()
        let workspace = try await PrivateWorkspace.create(operationID: UUID(), under: f.parent, diagnostics: sink)
        let url = try await workspace.write(f.privateBytes, as: .candidate)
        let alias = f.controls.appendingPathComponent("external-owned-link")
        XCTAssertEqual(link(url.path, alias.path), 0)
        try await T022Check.error(.recoveryRequired) { _ = try await workspace.finish(after: .completed) }
        XCTAssertEqual(try T022Check.status(url).st_nlink, 2)
        XCTAssertEqual(try Data(contentsOf: alias), f.privateBytes)
        try f.assertControls()
    }

    func testRegularArtifactIdentityReplacementIsNotDeleted() async throws {
        let f = try fixture(), sink = T022Diagnostics()
        let workspace = try await PrivateWorkspace.create(operationID: UUID(), under: f.parent, diagnostics: sink)
        let url = try await workspace.write(f.privateBytes, as: .candidate)
        let moved = f.controls.appendingPathComponent("detached-artifact")
        XCTAssertEqual(rename(url.path, moved.path), 0)
        try T022Check.writeControl(f.originalBytes, to: url)
        try await T022Check.error(.recoveryRequired) { _ = try await workspace.finish(after: .completed) }
        XCTAssertEqual(try Data(contentsOf: url), f.originalBytes)
        XCTAssertEqual(try Data(contentsOf: moved), f.privateBytes)
        try f.assertControls()
    }

    func testUnexpectedFileOrDirectoryDoesNotConferDeletionAuthority() async throws {
        let f = try fixture(), sink = T022Diagnostics()
        for isDirectory in [false, true] {
            let workspace = try await PrivateWorkspace.create(operationID: UUID(), under: f.parent, diagnostics: sink)
            let directory = try await workspace.directoryURL()
            let owned = try await workspace.write(f.privateBytes, as: .candidate)
            let unexpected = directory.appendingPathComponent("unregistered", isDirectory: isDirectory)
            let control: URL
            if isDirectory {
                try T022Check.makeDirectory(unexpected)
                control = unexpected.appendingPathComponent("unselected")
            } else { control = unexpected }
            try T022Check.writeControl(f.originalBytes, to: control)
            try await T022Check.error(.recoveryRequired) { _ = try await workspace.finish(after: .completed) }
            XCTAssertEqual(try Data(contentsOf: control), f.originalBytes)
            XCTAssertEqual(try Data(contentsOf: owned), f.privateBytes)
        }
        try f.assertControls()
    }

    func testLoosenedOperationPermissionsFailClosedWithoutRepairOrDeletion() async throws {
        let f = try fixture(), sink = T022Diagnostics()
        let workspace = try await PrivateWorkspace.create(operationID: UUID(), under: f.parent, diagnostics: sink)
        let directory = try await workspace.directoryURL()
        let url = try await workspace.write(f.privateBytes, as: .candidate)
        XCTAssertEqual(chmod(directory.path, 0o755), 0)
        defer { XCTAssertEqual(chmod(directory.path, 0o700), 0) }
        try await T022Check.error(.recoveryRequired) { _ = try await workspace.finish(after: .cancelled) }
        XCTAssertEqual(try T022Check.status(directory).st_mode & 0o777, 0o755)
        XCTAssertEqual(try Data(contentsOf: url), f.privateBytes)
        try f.assertControls()
    }

    func testRealRemovalPermissionFailureIsReportedAndDiagnosticHasNoPrivateData() async throws {
        let f = try fixture(), sink = T022Diagnostics(), id = UUID()
        let workspace = try await PrivateWorkspace.create(operationID: id, under: f.parent, diagnostics: sink)
        let directory = try await workspace.directoryURL()
        _ = try await workspace.write(f.privateBytes, as: .candidate)
        // Actual rmdir of the operation folder requires a writable parent.
        XCTAssertNotEqual(geteuid(), 0, "Permission control requires an ordinary test account")
        XCTAssertEqual(chmod(f.parent.path, 0o500), 0)
        defer { XCTAssertEqual(chmod(f.parent.path, 0o700), 0) }
        try await T022Check.error(.recoveryRequired) { _ = try await workspace.finish(after: .failed) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path))
        let records = await sink.records()
        XCTAssertEqual(records, [RedactedDiagnostic(operationID: id, code: .recoveryRequired)])
        try T022Check.redacted(records, absent: [directory.path, "T022_PRIVATE", "T022_ORIGINAL", "file:"])
        try f.assertControls()
    }

    func testNonPrivateArtifactPermissionsPreventCleanupWithoutRepair() async throws {
        let f = try fixture(), sink = T022Diagnostics()
        let workspace = try await PrivateWorkspace.create(operationID: UUID(), under: f.parent, diagnostics: sink)
        let url = try await workspace.write(f.privateBytes, as: .candidate)
        XCTAssertEqual(chmod(url.path, 0o644), 0)
        try await T022Check.error(.recoveryRequired) { _ = try await workspace.finish(after: .failed) }
        XCTAssertEqual(try T022Check.status(url).st_mode & 0o777, 0o644)
        XCTAssertEqual(try Data(contentsOf: url), f.privateBytes)
        try f.assertControls()
    }

    func testRealWritePermissionFailureDoesNotCreateOrReplaceAnArtifact() async throws {
        let f = try fixture(), sink = T022Diagnostics()
        let workspace = try await PrivateWorkspace.create(operationID: UUID(), under: f.parent, diagnostics: sink)
        let directory = try await workspace.directoryURL()
        XCTAssertNotEqual(geteuid(), 0, "Permission control requires an ordinary test account")
        XCTAssertEqual(chmod(directory.path, 0o500), 0)
        defer { XCTAssertEqual(chmod(directory.path, 0o700), 0) }
        try await T022Check.error(.permissionDenied) { _ = try await workspace.write(f.privateBytes, as: .candidate) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
        try f.assertControls()
    }

    func testReusingOperationIDDoesNotAdoptAnotherOwnersDirectory() async throws {
        let f = try fixture(), sink = T022Diagnostics(), id = UUID()
        let first = try await PrivateWorkspace.create(operationID: id, under: f.parent, diagnostics: sink)
        let second = try await PrivateWorkspace.create(operationID: id, under: f.parent, diagnostics: sink)
        let a = try await first.directoryURL(), b = try await second.directoryURL()
        XCTAssertNotEqual(a, b)
        let firstFile = try await first.write(f.privateBytes, as: .candidate)
        _ = try await second.write(f.originalBytes, as: .candidate)
        _ = try await second.finish(after: .cancelled)
        XCTAssertEqual(try Data(contentsOf: firstFile), f.privateBytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: b.path))
        try f.assertControls()
    }

    func testWriteAfterFinishedOperationIsRefusedWithoutRecreation() async throws {
        let f = try fixture(), sink = T022Diagnostics()
        let workspace = try await PrivateWorkspace.create(operationID: UUID(), under: f.parent, diagnostics: sink)
        let directory = try await workspace.directoryURL()
        _ = try await workspace.finish(after: .completed)
        try await T022Check.error(.accessRevoked) { _ = try await workspace.write(f.privateBytes, as: .candidate) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        try f.assertControls()
    }

    private func exerciseCleanup(_ terminal: PrivateWorkspaceTerminal) async throws {
        let f = try fixture(), sink = T022Diagnostics(), id = UUID()
        let workspace = try await PrivateWorkspace.create(operationID: id, under: f.parent, diagnostics: sink)
        let directory = try await workspace.directoryURL()
        var urls: [URL] = []
        for artifact in PrivateWorkspaceArtifact.allCases { urls.append(try await workspace.write(f.privateBytes, as: artifact)) }
        for url in urls { XCTAssertEqual(try Data(contentsOf: url), f.privateBytes) }
        let receipt = try await workspace.finish(after: terminal)
        XCTAssertEqual(receipt, PrivateWorkspaceCleanupReceipt(operationID: id, terminal: terminal,
            removedArtifactCount: PrivateWorkspaceArtifact.allCases.count))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        for url in urls { XCTAssertFalse(FileManager.default.fileExists(atPath: url.path)) }
        XCTAssertEqual(try f.parentEntries(), [])
        try f.assertControls()
    }

    private func fixture() throws -> T022OwnedFiles {
        let files = try T022OwnedFiles()
        addTeardownBlock { try files.removeFixture() }
        return files
    }
}

// Separate native packaging selection. Requires a parent-selected NORMAL product,
// not Bundle.main/test-host entitlements, generated XML or an archived old receipt.
nonisolated final class LocalBoundarySignedProductTests: XCTestCase {
    func testWorkerEntitlementPredicateRejectsUnknownAuthority() {
        let approved: [String: Any] = ["com.apple.security.app-sandbox": true, "com.apple.security.get-task-allow": true]
        XCTAssertTrue(T022Check.workerEntitlementsAreApproved(approved))
        for key in ["com.apple.security.temporary-exception.files.home-relative-path.read-write",
                    "com.apple.security.temporary-exception.files.home-relative-path.read-only",
                    "com.apple.security.temporary-exception.sbpl", "com.apple.security.application-groups",
                    "com.apple.security.network.client", "com.apple.security.unknown-authority"] {
            var unapproved = approved
            unapproved[key] = ["unselected-authority"]
            XCTAssertFalse(T022Check.workerEntitlementsAreApproved(unapproved), key)
        }
    }

    func testNormalHostSignatureRuntimeAndUnsandboxedBoundary() throws {
        let products = try T022SignedProducts.read()
        XCTAssertFalse(products.host.identifier.isEmpty)
        XCTAssertEqual(products.host.flags & 0x10000, 0x10000, "Host must retain CS_RUNTIME")
        T022Check.disabled("com.apple.security.app-sandbox", in: products.host.entitlements)
        // Host network use is allowed. No network-client absence assertion here.
    }

    func testEmbeddedWorkerIsSandboxedAndHasNoNetworkingOrBroadFileEntitlements() throws {
        let products = try T022SignedProducts.read()
        XCTAssertEqual(products.worker.identifier, "com.lad75020.LDUPdfDocumentWorker")
        XCTAssertEqual(products.worker.flags & 0x10000, 0x10000, "Worker must retain CS_RUNTIME")
        XCTAssertEqual(products.worker.entitlements["com.apple.security.app-sandbox"] as? Bool, true)
        XCTAssertTrue(T022Check.workerEntitlementsAreApproved(products.worker.entitlements), "Normal worker must match its reviewed closed entitlement profile")
        for key in ["com.apple.security.network.client", "com.apple.security.network.server",
                    "com.apple.security.files.user-selected.read-write", "com.apple.security.files.user-selected.read-only",
                    "com.apple.security.files.all", "com.apple.security.inherit",
                    "com.apple.security.temporary-exception.files.absolute-path.read-only",
                    "com.apple.security.temporary-exception.files.absolute-path.read-write",
                    "com.apple.security.temporary-exception.mach-lookup.global-name"] {
            T022Check.disabled(key, in: products.worker.entitlements)
        }
    }

    func testNormalProductsHaveMatchingSignedTeamAndNoCloudContainerAuthority() throws {
        let products = try T022SignedProducts.read()
        XCTAssertFalse(products.host.team.isEmpty)
        XCTAssertEqual(products.host.team, products.worker.team)
        for entitlements in [products.host.entitlements, products.worker.entitlements] {
            for key in ["com.apple.developer.icloud-container-identifiers", "com.apple.developer.icloud-services",
                        "com.apple.developer.ubiquity-container-identifiers", "com.apple.developer.ubiquity-kvstore-identifier"] {
                XCTAssertNil(entitlements[key], "No app-managed cloud authority is approved")
            }
        }
    }
}

@MainActor private final class T022RecordingBrowser: LocalBoundaryBrowserOpening {
    var accepts = true
    var failure: NSError?
    private(set) var targets: [URL] = []
    private(set) var mainThreadObservations: [Bool] = []

    private var onMainThread: Bool { Thread.isMainThread }

    func open(_ url: URL) async throws -> Bool {
        targets.append(url)
        mainThreadObservations.append(onMainThread)
        if let failure { throw failure }
        return accepts
    }
}

private actor T022Diagnostics: OutputPublicationDiagnosticSink {
    private var values: [RedactedDiagnostic] = []
    func emit(_ diagnostic: RedactedDiagnostic) async { values.append(diagnostic) }
    func records() -> [RedactedDiagnostic] { values }
}

private nonisolated enum T022FixtureFailure: Error {
    case filesystem, replacedFixture, missingNormalProduct, signature, signingInformation
}

private nonisolated enum T022Check {
    // Reviewed ordinary Development worker profile. Unknown keys are not authority.
    static func workerEntitlementsAreApproved(_ values: [String: Any]) -> Bool {
        let allowed: Set<String> = ["com.apple.security.app-sandbox", "com.apple.security.get-task-allow"]
        guard Set(values.keys).isSubset(of: allowed),
              values["com.apple.security.app-sandbox"] as? Bool == true else { return false }
        for value in values.values {
            guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return false }
        }
        return true
    }

    static func error(_ code: OperationErrorCode, file: StaticString = #filePath, line: UInt = #line,
                      _ body: @Sendable () async throws -> Void) async throws {
        do { try await body(); XCTFail("Expected a closed operation error", file: file, line: line) }
        catch { XCTAssertEqual((error as? OperationError)?.code, code, file: file, line: line) }
    }

    static func redacted(_ records: [RedactedDiagnostic], absent: [String]) throws {
        let data = try JSONEncoder().encode(records)
        let serialized = String(decoding: data, as: UTF8.self)
        for value in absent { XCTAssertFalse(serialized.contains(value), "Diagnostic retained private data") }
        let objects = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        for object in objects { XCTAssertEqual(Set(object.keys), Set(["operationID", "code"])) }
    }

    static func status(_ url: URL) throws -> stat {
        var value = stat()
        guard lstat(url.path, &value) == 0 else { throw T022FixtureFailure.filesystem }
        return value
    }

    static func privateItem(_ url: URL, kind: mode_t, permissions: mode_t) throws {
        let value = try status(url)
        XCTAssertEqual(value.st_mode & mode_t(S_IFMT), mode_t(kind))
        XCTAssertEqual(value.st_mode & 0o777, permissions)
        XCTAssertEqual(value.st_uid, geteuid())
        if kind == mode_t(S_IFREG) { XCTAssertEqual(value.st_nlink, 1) }
    }

    static func makeDirectory(_ url: URL) throws {
        guard mkdir(url.path, 0o700) == 0 else { throw T022FixtureFailure.filesystem }
    }

    static func writeControl(_ bytes: Data, to url: URL) throws {
        try bytes.write(to: url, options: .withoutOverwriting)
        guard chmod(url.path, 0o600) == 0 else { throw T022FixtureFailure.filesystem }
    }

    static func disabled(_ key: String, in entitlements: [String: Any]) {
        guard let value = entitlements[key] else { return }
        XCTAssertEqual(value as? Bool, false, "Unexpected entitlement value or authority")
    }
}

private nonisolated struct T022OwnedFiles: Sendable {
    let root: URL
    let parent: URL
    let controls: URL
    let original: URL
    let unselected: URL
    let originalBytes = Data("T022_ORIGINAL_UNCHANGED".utf8)
    let privateBytes = Data("T022_PRIVATE_PDF_DERIVED_TEXT_THUMBNAIL".utf8)
    private let rootDevice: Int32
    private let rootInode: UInt64
    private let originalInode: UInt64
    private let unselectedInode: UInt64

    init() throws {
        root = try physicalTestTemporaryDirectory().appendingPathComponent("ldupdf-t022-" + UUID().uuidString, isDirectory: true)
        parent = root.appendingPathComponent("parent", isDirectory: true)
        controls = root.appendingPathComponent("controls", isDirectory: true)
        original = controls.appendingPathComponent("source.pdf")
        unselected = controls.appendingPathComponent("unselected.pdf")
        try T022Check.makeDirectory(root)
        try T022Check.makeDirectory(parent)
        try T022Check.makeDirectory(controls)
        try T022Check.writeControl(originalBytes, to: original)
        try T022Check.writeControl(originalBytes, to: unselected)
        let info = try T022Check.status(root)
        rootDevice = info.st_dev; rootInode = info.st_ino
        originalInode = try T022Check.status(original).st_ino
        unselectedInode = try T022Check.status(unselected).st_ino
    }

    func parentEntries() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: parent.path).sorted()
    }

    func assertControls() throws {
        XCTAssertEqual(try T022Check.status(original).st_ino, originalInode)
        XCTAssertEqual(try T022Check.status(unselected).st_ino, unselectedInode)
        XCTAssertEqual(try Data(contentsOf: original), originalBytes)
        XCTAssertEqual(try Data(contentsOf: unselected), originalBytes)
        XCTAssertEqual(SHA256.hash(data: try Data(contentsOf: original)), SHA256.hash(data: originalBytes))
    }

    func removeFixture() throws {
        let actual = try T022Check.status(root)
        guard actual.st_dev == rootDevice, actual.st_ino == rootInode,
              actual.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR), actual.st_uid == geteuid() else {
            throw T022FixtureFailure.replacedFixture
        }
        // Test harness only: this UUID root and every target/link were synthesized
        // by this fixture. Production cleanup must NEVER use recursive removeItem.
        try FileManager.default.removeItem(at: root)
    }
}

private nonisolated struct T022SignedProducts {
    nonisolated struct Signature {
        let identifier: String
        let team: String
        let flags: UInt32
        let entitlements: [String: Any]
    }
    let host: Signature
    let worker: Signature

    static func read() throws -> T022SignedProducts {
        let path: String
        if let supplied = ProcessInfo.processInfo.environment["LDUPDF_T022_NORMAL_APP"], !supplied.isEmpty {
            path = supplied
        } else {
            // RunSomeTests has no environment override. The parent freezes a normal
            // BuildProject product before XCTest re-signs its own host/helper copy.
            var repository = URL(fileURLWithPath: #filePath)
            for _ in 0..<5 { repository.deleteLastPathComponent() }
            let reference = repository.appendingPathComponent("Documentation/Evidence/T022/normal-app-reference.json")
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: reference)) as? [String: String])
            path = try XCTUnwrap(object["appPath"])
            for (key, relative) in [("hostSHA256", "Contents/MacOS/LDUPdf"),
                ("workerSHA256", "Contents/XPCServices/LDUPdfDocumentWorker.xpc/Contents/MacOS/LDUPdfDocumentWorker")] {
                let bytes = try Data(contentsOf: URL(fileURLWithPath: path).appendingPathComponent(relative))
                let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
                XCTAssertEqual(hash, try XCTUnwrap(object[key]), "Frozen normal product changed")
            }
        }
        let app = URL(fileURLWithPath: path, isDirectory: true)
        guard app.pathExtension == "app", !app.path.contains(".xctest"), !app.path.contains("xctrunner") else {
            throw T022FixtureFailure.missingNormalProduct
        }
        let worker = app.appendingPathComponent("Contents/XPCServices/LDUPdfDocumentWorker.xpc", isDirectory: true)
        return try T022SignedProducts(host: signature(app), worker: signature(worker))
    }

    private static func signature(_ url: URL) throws -> Signature {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, SecCSFlags(rawValue: 0), &code) == errSecSuccess,
              let code else { throw T022FixtureFailure.signature }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString("anchor apple generic" as CFString, SecCSFlags(rawValue: 0),
            &requirement) == errSecSuccess, let requirement else { throw T022FixtureFailure.signature }
        guard SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures),
            requirement) == errSecSuccess else { throw T022FixtureFailure.signature }
        var dictionary: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &dictionary) == errSecSuccess,
              let info = dictionary as? [String: Any],
              let identifier = info[kSecCodeInfoIdentifier as String] as? String,
              let team = info[kSecCodeInfoTeamIdentifier as String] as? String,
              let flags = info[kSecCodeInfoFlags as String] as? NSNumber else {
            throw T022FixtureFailure.signingInformation
        }
        // Unsandboxed host can legitimately have no entitlement dictionary.
        let entitlements: [String: Any]
        if let raw = info[kSecCodeInfoEntitlementsDict as String] {
            guard let values = raw as? [String: Any] else { throw T022FixtureFailure.signingInformation }
            entitlements = values
        } else { entitlements = [:] }
        return Signature(identifier: identifier, team: team, flags: flags.uint32Value, entitlements: entitlements)
    }
}
