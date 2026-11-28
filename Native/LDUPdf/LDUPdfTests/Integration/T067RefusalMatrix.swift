import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

@MainActor private func t067Refusal(_ action: () async throws -> OperationErrorCode?) async throws -> OperationErrorCode? {
    do { return try await action() }
    catch let error as OperationError { return error.code }
}

private func t067LegacyWordContainer() -> Data {
    let sector = 512
    let endOfChain: UInt32 = 0xFFFFFFFE
    var bytes = Data(repeating: 0, count: 11 * sector)
    func put16(_ value: UInt16, at offset: Int) {
        for digit in 0..<2 { bytes[offset + digit] = UInt8(truncatingIfNeeded: value >> (digit * 8)) }
    }
    func put32(_ value: UInt32, at offset: Int) {
        for digit in 0..<4 { bytes[offset + digit] = UInt8(truncatingIfNeeded: value >> (digit * 8)) }
    }
    func entry(_ name: String, at offset: Int, type: UInt8, child: UInt32, start: UInt32, size: UInt32) {
        let units = Array(name.utf16) + [0]
        for (index, unit) in units.enumerated() { put16(unit, at: offset + index * 2) }
        put16(UInt16(units.count * 2), at: offset + 64)
        bytes[offset + 66] = type
        bytes[offset + 67] = 1
        put32(.max, at: offset + 68)
        put32(.max, at: offset + 72)
        put32(child, at: offset + 76)
        put32(start, at: offset + 116)
        put32(size, at: offset + 120)
    }
    bytes.replaceSubrange(0..<8, with: [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1])
    put16(0x3E, at: 24)
    put16(3, at: 26)
    put16(0xFFFE, at: 28)
    put16(9, at: 30)
    put16(6, at: 32)
    put32(1, at: 44)
    put32(1, at: 48)
    put32(4096, at: 56)
    put32(endOfChain, at: 60)
    put32(endOfChain, at: 68)
    for slot in 1..<109 { put32(.max, at: 76 + slot * 4) }
    for slot in 0..<128 { put32(.max, at: sector + slot * 4) }
    put32(0xFFFFFFFD, at: sector)
    put32(endOfChain, at: sector + 4)
    for slot in 2..<9 { put32(UInt32(slot + 1), at: sector + slot * 4) }
    put32(endOfChain, at: sector + 36)
    entry("Root Entry", at: 2 * sector, type: 5, child: 1, start: endOfChain, size: 0)
    entry("WordDocument", at: 2 * sector + 128, type: 2, child: .max, start: 2, size: 4096)
    put16(0xA5EC, at: 3 * sector)
    put16(0x00C1, at: 3 * sector + 2)
    return bytes
}

@MainActor extension ConversionMatrixTests {
    func refuseT067Conversion() async throws {
        let root = try t067Scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let creation = T067CreationFixture(root: root)
        defer { creation.client.close() }
        let rejectedInputs: [(String, ConversionFormat, Data)] = [
            ("garbage.docx", .docx, Data("This is not an OOXML container.".utf8)),
            ("legacy.doc", .docx, t067LegacyWordContainer()),
            ("remote.html", .html, Data(#"<html><body><p>Remote</p><img src="https://example.invalid/swatch.png"></body></html>"#.utf8)),
            ("script.html", .html, Data(#"<html><body><p>Active</p><script>void(0)</script></body></html>"#.utf8))
        ]
        let refused = root.appendingPathComponent("refused.pdf")
        for (filename, format, bytes) in rejectedInputs {
            let source = root.appendingPathComponent(filename)
            try bytes.write(to: source, options: .withoutOverwriting)
            let before = try t067Entries(root)
            let code = try await t067Refusal {
                let result = try await creation.coordinator.create([.selected(.init(selection: t067Selection(source), format: format))],
                    combination: .combined, destinations: [t067Selection(refused, output: true)]) { _ in
                        XCTFail("\(filename) unexpectedly reached fidelity review")
                        return true
                    }
                XCTAssertTrue(result.published.isEmpty, filename)
                return result.failure?.code
            }
            XCTAssertEqual(code, .unsupportedContent, filename)
            XCTAssertEqual(try t067Entries(root), before, filename)
            XCTAssertEqual(try Data(contentsOf: source), bytes, filename)
        }

        let restrictedRoot = root.appendingPathComponent("restricted", isDirectory: true)
        try FileManager.default.createDirectory(at: restrictedRoot, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let restricted = try t067Encrypted(locked: true)
        let independent = try t067Value(PDFDocument(data: restricted), "Invalid encrypted fixture")
        try t067Require(independent.isEncrypted && independent.isLocked, "Fixture is not encrypted and locked on read")
        try t067Require(independent.unlock(withPassword: "T067-reader-only"), "Fixture user credential was rejected")
        try t067Require(!independent.allowsCopying, "Fixture is not copy-restricted")
        // The product may refuse the copy-restricted source at admission (before
        // any export) or at the export gate; either is a refusal with no output.
        let opened: T101HostedFixture
        do {
            opened = try await t067Open(restricted, root: restrictedRoot, credential: try .init(password: "T067-reader-only"))
        } catch let error as OperationError {
            XCTAssertEqual(error.code, .unsupportedContent, "Copy-restricted admission refusal")
            XCTAssertFalse(try t067Entries(restrictedRoot).contains("refused.txt"), "No export output")
            XCTAssertEqual(try Data(contentsOf: restrictedRoot.appendingPathComponent("selected.pdf")), restricted)
            return try await refuseT067ConversionRemainder(root)
        }
        let restrictedBefore = try t067Entries(restrictedRoot)
        let restrictedCode = try await t067Refusal {
            var controls = ExportControls()
            controls.format = .txt
            let result = try await ConversionCoordinator(reader: opened.reader).export(opened.session.sessionID,
                revision: opened.revision, pages: [0], options: controls.options(),
                destination: t067Selection(restrictedRoot.appendingPathComponent("refused.txt"), output: true)) { _ in
                    XCTFail("Encrypted export reached review")
                    return true
                }
            XCTAssertTrue(result.saved.isEmpty)
            return result.failure
        }
        XCTAssertEqual(restrictedCode, .unsupportedContent)
        XCTAssertEqual(try t067Entries(restrictedRoot), restrictedBefore)
        XCTAssertEqual(try Data(contentsOf: opened.source), restricted)
        try await opened.reader.close(session: opened.session.sessionID, operationID: UUID())
        try await refuseT067ConversionRemainder(root)
    }

    private func refuseT067ConversionRemainder(_ root: URL) async throws {

        let cleanRoot = root.appendingPathComponent("ordinary", isDirectory: true)
        try FileManager.default.createDirectory(at: cleanRoot, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let fixture = try await t067Open(t067RichPDF(), root: cleanRoot)
        let beforeCancel = try t067Entries(cleanRoot)
        var reviewed = false
        let task = Task { @MainActor in
            try await fixture.export(.html, pages: [0], review: { _ in
                reviewed = true
                withUnsafeCurrentTask { $0?.cancel() }
                return true
            })
        }
        let cancelled = try await task.value
        XCTAssertTrue(reviewed)
        XCTAssertEqual(cancelled.failure, .cancelled)
        XCTAssertTrue(cancelled.saved.isEmpty)
        XCTAssertNil(cancelled.htmlFolderResidue)
        XCTAssertEqual(try t067Entries(cleanRoot), beforeCancel)
        XCTAssertEqual(try Data(contentsOf: fixture.source), fixture.bytes)

        let folder = cleanRoot.appendingPathComponent("out_files", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let sentinel = folder.appendingPathComponent("keep.txt")
        let original = Data("Keep this existing destination folder".utf8)
        try original.write(to: sentinel, options: .withoutOverwriting)
        let beforeCollision = try t067Entries(cleanRoot)
        let collision = try await fixture.export(.html, pages: [0])
        XCTAssertEqual(collision.failure, .nameCollision)
        XCTAssertEqual(collision.failedName, folder.lastPathComponent)
        XCTAssertTrue(collision.saved.isEmpty)
        XCTAssertNil(collision.htmlFolderResidue)
        XCTAssertEqual(try t067Entries(cleanRoot), beforeCollision)
        XCTAssertEqual(try t067Entries(folder), [sentinel.lastPathComponent])
        XCTAssertEqual(try Data(contentsOf: sentinel), original)
        XCTAssertEqual(try Data(contentsOf: fixture.source), fixture.bytes)
        try await fixture.reader.close(session: fixture.session.sessionID, operationID: UUID())
    }
}
