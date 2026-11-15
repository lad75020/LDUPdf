import CryptoKit
import Foundation
import XCTest
@testable import LDUPdf

// New routing coverage only. Source overlay authored before implementation;
// compilation and RED execution are UNRUN in this source-only lane.
nonisolated final class ExportCoordinatorTests: XCTestCase {
    func testSelectedNewCopyUsesInjectedPublisherAndStableTransaction() async throws {
        let fixture = try CoordinatorFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let publisher = fixture.publisher()
        let coordinator = ExportCoordinator(publisher: publisher)
        let receipt = try await coordinator.publish(fixture.request)
        XCTAssertEqual(receipt.transactionID, fixture.request.transactionID)
        XCTAssertEqual(try Data(contentsOf: fixture.destination), fixture.output)
        XCTAssertEqual(try Data(contentsOf: fixture.source), fixture.original)
        // A second call, including the same correlation ID, must refuse a collision.
        do {
            _ = try await coordinator.publish(fixture.request)
            XCTFail("Expected a new destination selection")
        } catch let error as OperationError {
            XCTAssertEqual(error.code, .nameCollision)
        }
        XCTAssertEqual(try Data(contentsOf: fixture.destination), fixture.output)
        XCTAssertEqual(try Data(contentsOf: fixture.source), fixture.original)
    }

    func testCoordinatorPropagatesPublisherRoleDenialWithoutOutput() async throws {
        let fixture = try CoordinatorFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let base = fixture.request
        let bad = OutputPublicationRequest(transactionID: base.transactionID,
            source: base.source, expectedSource: base.expectedSource,
            destination: FileAccessSelection(id: base.destination.id,
                bookmark: base.destination.bookmark, role: .sourceRead),
            artifact: base.artifact, intent: base.intent)
        do {
            _ = try await ExportCoordinator(publisher: fixture.publisher()).publish(bad)
            XCTFail("Expected selected-role denial")
        } catch let error as OperationError {
            XCTAssertEqual(error.code, .permissionDenied)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.destination.path))
        XCTAssertEqual(try Data(contentsOf: fixture.source), fixture.original)
    }
}

private nonisolated struct CoordinatorFixture {
    let root: URL
    let source: URL
    let destination: URL
    let workspace: URL
    let original = Data("SYNTHETIC_SOURCE".utf8)
    let output = Data("SYNTHETIC_OUTPUT".utf8)
    let request: OutputPublicationRequest

    init() throws {
        root = try physicalTestTemporaryDirectory()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        source = root.appendingPathComponent("source")
        destination = root.appendingPathComponent("destination")
        workspace = root.appendingPathComponent("private", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        try original.write(to: source)
        let artifact = workspace.appendingPathComponent("input")
        try output.write(to: artifact)
        let attributes = try FileManager.default.attributesOfItem(atPath: source.path)
        let volume = try XCTUnwrap(attributes[.systemNumber] as? NSNumber)
        let inode = try XCTUnwrap(attributes[.systemFileNumber] as? NSNumber)
        let sourceSelection = FileAccessSelection(id: UUID(), bookmark: Data(source.path.utf8), role: .sourceRead)
        let targetSelection = FileAccessSelection(id: UUID(), bookmark: Data(destination.path.utf8), role: .outputWrite)
        request = OutputPublicationRequest(transactionID: UUID(), source: sourceSelection,
            expectedSource: FileAccessFingerprint(identity: FileAccessResourceIdentity(
                volumeID: volume.uint64Value, fileID: inode.uint64Value),
                sha256: coordinatorHash(original), byteCount: Int64(original.count)),
            destination: targetSelection, artifact: OutputVerifiedFileArtifact(url: artifact,
                sha256: coordinatorHash(output), byteCount: Int64(output.count), verificationID: UUID()), intent: .newCopy)
    }

    func publisher() -> OutputPublisher {
        let scope = CoordinatorScope()
        return OutputPublisher(grants: FileGrantStore(scopeProvider: scope), scopeProvider: scope,
            privateWorkspaceURL: workspace, ioObserver: FileAccessNoopIOObserver(), diagnostics: CoordinatorDiagnostics())
    }
}

// OS-boundary substitute, never a filesystem publisher or genuine sandbox proof.
private nonisolated struct CoordinatorScope: FileAccessScopeProvider {
    func resolve(_ selection: FileAccessSelection) async throws -> FileAccessResolvedSelection {
        FileAccessResolvedSelection(selectionID: selection.id,
            url: URL(fileURLWithPath: String(decoding: selection.bookmark, as: UTF8.self)), isStale: false)
    }
    func startAccessing(_ selection: FileAccessResolvedSelection) async throws -> Bool { true }
    func stopAccessing(_ selection: FileAccessResolvedSelection) async {}
}

private nonisolated struct CoordinatorDiagnostics: OutputPublicationDiagnosticSink {
    func emit(_ diagnostic: RedactedDiagnostic) async {}
}

private nonisolated func coordinatorHash(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}
