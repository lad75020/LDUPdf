import CryptoKit
import Darwin
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

@MainActor final class T070FormServiceTests: XCTestCase {
    private let t070Manifest = PageManifest(pageIDs: (0..<2).map { _ in PageID(rawValue: UUID()) })

    func testInventoryIsReadOnlyAndRevisionBound() async throws {
        let bytes = T068Fixture.make(.plain)
        let session = SessionID(rawValue: UUID()), revision = RevisionID(rawValue: UUID())
        let first = try await t070Run(.inventory, bytes, session: session, revision: revision)
        let repeated = try await t070Run(.inventory, bytes, session: session, revision: revision)
        let fields = try t070Fields(first)
        XCTAssertEqual(first.reply?.revision, RevisionBinding(revisionID: revision, contentHash: t070Hash(bytes)))
        XCTAssertEqual(first.reply?.formInventory, repeated.reply?.formInventory)
        XCTAssertEqual(Set(fields.keys), ["person.name", "office.name", "accepted", "contact", "topics", "region", "initials"])
        XCTAssertEqual(fields["person.name"]?.widgets.first?.pageID, t070Manifest.pageIDs[0])
        XCTAssertEqual(fields["office.name"]?.widgets.first?.pageID, t070Manifest.pageIDs[1])
        XCTAssertEqual(fields["person.name"]?.flags.required, true)
        XCTAssertEqual(fields["office.name"]?.flags.readOnly, true)
        XCTAssertEqual(fields["contact"]?.widgets.compactMap(\.radioOptionID), ["Email", "Phone"])
        XCTAssertNotNil(fields["contact"]?.groupID)
        XCTAssertEqual(fields["topics"]?.options.map(\.label), ["Design", "Quality"])
        XCTAssertEqual(fields["initials"]?.type, .signature)
        XCTAssertNil(fields["initials"]?.currentValue)
    }

    func testSetValueRegeneratesAppearanceAndPreservesUnrelatedFields() async throws {
        let bytes = T068Fixture.make(.plain)
        try await t070VerifyChange(bytes, field: "person.name", value: .text("Revised"), readsBack: .text("Revised"))
        try await t070VerifyChange(bytes, field: "accepted", value: .checkbox(true), readsBack: .checkboxState("Approved"))
        try await t070VerifyChange(bytes, field: "contact", value: .radio("Phone"), readsBack: .radio("Phone"))
        try await t070VerifyChange(bytes, field: "topics", value: .list(["qa", "design"]), readsBack: .list(["design", "qa"]))
        try await t070VerifyChange(bytes, field: "region", value: .combo("south"), readsBack: .combo("south"))
    }

    func testSingleSelectListPersistsOneOption() async throws {
        let flags = "/Ff 2097152"
        let plain = String(decoding: T068Fixture.make(.plain), as: UTF8.self)
        let fixture = plain.replacingOccurrences(of: flags,
            with: "/Ff 0".padding(toLength: flags.count, withPad: " ", startingAt: 0))
            .replacingOccurrences(of: "/V [(design)]", with: "/V (design)  ")
        XCTAssertEqual(fixture.utf8.count, plain.utf8.count)
        try await t070VerifyChange(Data(fixture.utf8), field: "topics", value: .list(["qa"]), readsBack: .list(["qa"]))
    }

    func testRefusalsLeaveSourceAndStageUnchanged() async throws {
        let bytes = T068Fixture.make(.plain)
        let refusals: [(String, FieldValue, OperationErrorCode)] = [
            ("unregistered", .text("Revised"), .unsupportedContent),
            ("contact", .radio("Fax"), .unsupportedContent),
            ("region", .combo("west"), .unsupportedContent),
            ("accepted", .text("Approved"), .unsupportedContent),
            ("office.name", .text("Revised"), .permissionDenied),
            ("initials", .signature(UUID()), .unsupportedContent)
        ]
        for (field, value, code) in refusals {
            let result = try await t070Run(t070Set(field, value), bytes)
            XCTAssertEqual(result.error?.code, code, field)
        }
        let command = try t070Set("person.name", .text("Revised"))
        let restricted = try await t070Run(command, T068Fixture.make(.restricted))
        XCTAssertEqual(restricted.error?.code, .permissionDenied)
        let signed = try await t070Run(command, T068Fixture.make(.signed))
        XCTAssertEqual(signed.error?.code, .fidelityRequiresReview)
        let needsAppearances = try await t070Run(command, T068Fixture.make(.needsAppearances))
        XCTAssertEqual(needsAppearances.error?.code, .unsupportedContent)
        let stale = try await t070Run(command, bytes, stale: true)
        XCTAssertEqual(stale.error?.code, .revisionConflict)
    }

    func testUnsafeFormsRefuseBeforeInventoryOrStaging() async throws {
        let command = try t070Set("person.name", .text("Revised"))
        for kind in [T068Fixture.Kind.xfa, .script, .action] {
            let bytes = T068Fixture.make(kind)
            let inventory = try await t070Run(.inventory, bytes)
            let mutation = try await t070Run(command, bytes)
            XCTAssertNil(inventory.reply?.formInventory)
            XCTAssertEqual(inventory.error?.code, .unsupportedContent, "\(kind)")
            XCTAssertEqual(mutation.error?.code, .unsupportedContent, "\(kind)")
        }
    }

    private struct T070Result {
        let reply: FoundationStageReply?
        let error: OperationError?
        let candidate: Data
    }

    private func t070VerifyChange(_ bytes: Data, field: String, value: FieldValue, readsBack: FieldValue) async throws {
        let original = try t070Fields(await t070Run(.inventory, bytes))
        let result = try await t070Run(t070Set(field, value), bytes)
        XCTAssertNil(result.error)
        let receipt = try XCTUnwrap(result.reply?.stage)
        XCTAssertNotEqual(bytes, result.candidate)
        XCTAssertEqual(receipt.byteCount, Int64(result.candidate.count))
        XCTAssertEqual(receipt.contentHash, t070Hash(result.candidate))
        let reopened = try t070Fields(await t070Run(.inventory, result.candidate))
        XCTAssertEqual(Set(reopened.keys), Set(original.keys))
        for (name, before) in original {
            let after = try XCTUnwrap(reopened[name])
            XCTAssertEqual(after.type, before.type)
            XCTAssertEqual(after.choiceMode, before.choiceMode)
            XCTAssertEqual(after.flags, before.flags)
            XCTAssertEqual(after.options, before.options)
            XCTAssertEqual(after.defaultValue, before.defaultValue)
            XCTAssertEqual(after.groupID != nil, before.groupID != nil)
            XCTAssertEqual(after.widgets.map(\.pageID), before.widgets.map(\.pageID))
            XCTAssertEqual(after.widgets.map(\.bounds), before.widgets.map(\.bounds))
            XCTAssertEqual(after.widgets.map(\.radioOptionID), before.widgets.map(\.radioOptionID))
            XCTAssertEqual(after.currentValue, name == field ? readsBack : before.currentValue, name)
            XCTAssertEqual(after.appearanceState, name == field ? .stored : before.appearanceState, name)
        }
        let pdf = try XCTUnwrap(PDFDocument(data: result.candidate))
        XCTAssertTrue(pdf.page(at: 0)?.string?.contains("T068 PAGE ONE") == true)
        XCTAssertTrue(pdf.page(at: 1)?.string?.contains("T068 PAGE TWO") == true)
        XCTAssertTrue(pdf.page(at: 0)?.annotations.contains { $0.type == "Square" || $0.type == "/Square" } == true)
    }

    private func t070Set(_ field: String, _ value: FieldValue) throws -> FormCommand {
        .setValue(try FormValueChange(field: field, value: value))
    }

    private func t070Fields(_ result: T070Result) throws -> [String: FormField] {
        XCTAssertNil(result.error)
        let inventory = try XCTUnwrap(result.reply?.formInventory)
        return Dictionary(uniqueKeysWithValues: inventory.fields.map { ($0.fullyQualifiedName, $0) })
    }

    private func t070Run(_ command: FormCommand, _ bytes: Data, session: SessionID = SessionID(rawValue: UUID()),
                         revision: RevisionID = RevisionID(rawValue: UUID()), stale: Bool = false) async throws -> T070Result {
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("t070-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let sourceURL = directory.appendingPathComponent("source.pdf"), stageURL = directory.appendingPathComponent("stage.pdf")
        try bytes.write(to: sourceURL, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: sourceURL.path)
        let sourceFD = Darwin.open(sourceURL.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard sourceFD >= 0 else { throw OperationError(code: .verificationFailed) }
        let source = FileHandle(fileDescriptor: sourceFD, closeOnDealloc: true)
        defer { try? source.close() }
        let stageFD = Darwin.open(stageURL.path, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard stageFD >= 0 else { throw OperationError(code: .verificationFailed) }
        let stage = FileHandle(fileDescriptor: stageFD, closeOnDealloc: true)
        defer { try? stage.close() }
        let binding = RevisionBinding(revisionID: revision, contentHash: t070Hash(bytes))
        let operation = OperationRequest(operationID: UUID(), sessionID: session,
            expectedRevisionID: stale ? RevisionID(rawValue: UUID()) : revision,
            command: .forms(command: command), idempotencyKey: UUID())
        let descriptor = WorkerSourceDescriptor(operationID: operation.operationID, sessionID: session, revision: binding,
            identity: SourceIdentity(resourceIdentifier: try t070Identity(sourceFD), contentHash: binding.contentHash),
            byteCount: Int64(bytes.count))
        let transport = WorkerTransportRequest(schemaVersion: 1, operation: operation, sources: [descriptor],
            stage: .init(stageID: UUID(), resourceIdentifier: try t070Identity(stageFD),
                byteLimit: WorkerTransportCodec.maximumStageBytes))
        let readOnly = command == .inventory
        let request = FoundationStageRequest(transport: transport, manifest: t070Manifest,
            phase: readOnly ? .formInventory : .formSetValue)
        let client = DocumentWorkerClient()
        var reply: FoundationStageReply?, error: OperationError?
        do {
            reply = try await client.execute(request, credential: nil, sources: [source], stages: readOnly ? [] : [stage])
            error = reply?.error
        } catch let failure as OperationError { error = failure }
        let candidate = try Data(contentsOf: stageURL)
        XCTAssertEqual(try Data(contentsOf: sourceURL), bytes)
        XCTAssertTrue(client.foundationDrained)
        if readOnly || error != nil {
            XCTAssertTrue(candidate.isEmpty)
            XCTAssertNil(reply?.stage)
        }
        return T070Result(reply: reply, error: error, candidate: candidate)
    }

    private func t070Hash(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private func t070Identity(_ descriptor: Int32) throws -> Data {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw OperationError(code: .verificationFailed) }
        return Data([UInt64(UInt32(bitPattern: info.st_dev)), UInt64(info.st_ino)].flatMap { value in
            (0..<8).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
        })
    }
}
