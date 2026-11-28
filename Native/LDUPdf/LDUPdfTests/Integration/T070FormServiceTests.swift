import CryptoKit
import Darwin
import Foundation
import PDFKit
#if T035_TEST_HOST
import Security
#endif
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

    func testInventoryReturnsRevisionBoundFlattenCandidatesWithRawOrdinals() async throws {
        let bytes = T068Fixture.make(.plain)
        let named = try await t070Run(.inventory, bytes)
        let namedChoice = try t070OnlyAnnotation(named)
        XCTAssertEqual(namedChoice.target.annotationID, UUID(uuidString: T068Fixture.squareID))

        for replacement in ["", "/NM (Author note)"] {
            let variant = try t070InventoryVariant("/NM (\(T068Fixture.squareID))", replacement)
            let unnamed = try await t070Run(.inventory, variant)
            let fallback = try t070OnlyAnnotation(unnamed)
            let hash = t070Hash(variant)
            let digest = Array(SHA256.hash(data: Data("\(hash):0:1".utf8)))
            let expected = UUID(uuid: (digest[0], digest[1], digest[2], digest[3], digest[4], digest[5], digest[6], digest[7],
                                       digest[8], digest[9], digest[10], digest[11], digest[12], digest[13], digest[14], digest[15]))
            XCTAssertEqual(unnamed.reply?.revision.contentHash, hash)
            XCTAssertEqual(fallback.target.annotationID, expected)
        }
    }

    func testInventoryRefusesIneligibleFlattenCandidatesWithoutLosingForms() async throws {
        let cases = [
            ("/Rect [215 260 247 292]", "/Rect [247 260 215 292]"),
            ("/Rect [215 260 247 292]", "/Rect [215 260 321 292]"),
            ("/Rect [215 260 247 292] /F 4", "/Rect [215 260 247 292] /F 6"),
            ("/Contents 6 0 R /Annots", "/Contents 6 0 R /CropBox [0 0 300 360] /Annots"),
            ("/NM (\(T068Fixture.squareID))", "/NM <FEFF00>"),
            ("/NM (T068-office)", "/NM (\(T068Fixture.squareID))"),
            ("/Annots [11 0 R]", "/Annots [11 0 R 19 0 R]")
        ]
        for (original, replacement) in cases {
            let result = try await t070Run(.inventory, t070InventoryVariant(original, replacement))
            XCTAssertEqual(try t070Fields(result).count, 7, replacement)
            let catalog = try XCTUnwrap(result.reply?.formInventory?.flattenAnnotations, replacement)
            XCTAssertTrue(catalog.choices.isEmpty, replacement)
            XCTAssertFalse(catalog.isComplete, replacement)
        }
    }

    func testInventoryAndApplyAgreeOnSquareStructuralGates() async throws {
        let target = try FlattenTarget(pageID: t070Manifest.pageIDs[0], annotationID: XCTUnwrap(UUID(uuidString: T068Fixture.squareID)))
        let accepted = ["", "/Type /Annot /CA 1.0 /BM /Normal", "/CA null /BM null /IRT null"]
        let refused = ["/Type /Other", "/IRT 12 0 R", "/Popup 12 0 R", "/StructParent 0", "/FT /Tx",
                       "/CA 0.5", "/CA (1)", "/BM /Multiply", "/BM [/Normal]"]
        for entries in accepted + refused {
            let source = try t070InventoryVariant("/Type /Annot /Subtype /Square", "/Subtype /Square \(entries)")
            let inventory = try await t070Run(.inventory, source)
            XCTAssertEqual(try t070Fields(inventory).count, 7, entries)
            let catalog = try XCTUnwrap(inventory.reply?.formInventory?.flattenAnnotations, entries)
            let flatten = try await t070Flatten(target, source)
            if accepted.contains(entries) {
                XCTAssertTrue(catalog.isComplete, entries)
                XCTAssertEqual(catalog.choices.map(\.target), [target], entries)
                XCTAssertNil(flatten.error, entries)
                XCTAssertNotNil(flatten.reply?.stage, entries)
            } else {
                XCTAssertFalse(catalog.isComplete, entries)
                XCTAssertTrue(catalog.choices.isEmpty, entries)
                XCTAssertEqual(flatten.error?.code, .unsupportedContent, entries)
            }
        }
    }

    func testInventoryAndApplyEnforcePerPageAnnotationCap() async throws {
        let target = try FlattenTarget(pageID: t070Manifest.pageIDs[0], annotationID: XCTUnwrap(UUID(uuidString: T068Fixture.squareID)))
        // Distinct, page-owned annotations isolate the count limit from duplicate and cross-page ownership guards.
        let extra = (32..<1032).map { "\($0) 0 obj\n<< /Type /Annot /Subtype /Square /P 4 0 R /Rect [200 200 210 210] /F 4 >>\nendobj\n" }
        let refs = (32..<1032).map { "\($0) 0 R" }.joined(separator: " ")
        let source = try t070InventoryVariant("/Annots [11 0 R]", "/Annots [11 0 R \(refs)]", extraObjects: extra)
        let inventory = try await t070Run(.inventory, source)
        XCTAssertEqual(inventory.error?.code, .resourceLimit)
        XCTAssertNil(inventory.reply?.formInventory)
        let flatten = try await t070Flatten(target, source)
        XCTAssertEqual(flatten.error?.code, .resourceLimit)
    }

    #if DEBUG
    func testInventoryCancellationUsesStandardWatchdogAndReturnsNoCatalog() async throws {
        let result = try await t070Run(.inventory, T068Fixture.make(.plain), cancelInventory: true)
        XCTAssertEqual(result.error?.code, .cancelled)
        XCTAssertNil(result.reply)
    }
    #endif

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
            ("office.name", .text("Revised"), .permissionDenied)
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

    func testT073EmptyWritableSignatureFieldRejectsLegacyUUID() async throws {
        let bytes = T068Fixture.make(.plain)
        let session = SessionID(rawValue: UUID()), revision = RevisionID(rawValue: UUID())
        let inventory = try await t070Run(.inventory, bytes, session: session, revision: revision)
        let inspection = try XCTUnwrap(inventory.reply?.inspection)
        XCTAssertFalse(inspection.permissions.encrypted)
        XCTAssertEqual(inspection.signatureCount, 0)
        XCTAssertEqual(inventory.reply?.revision, RevisionBinding(revisionID: revision, contentHash: t070Hash(bytes)))
        let signatureFields = try t070Fields(inventory).values.filter { $0.type == .signature }
        XCTAssertEqual(signatureFields.map(\.fullyQualifiedName), ["initials"])
        let field = try XCTUnwrap(signatureFields.first)
        XCTAssertFalse(field.flags.readOnly)
        XCTAssertNil(field.currentValue)

        let command = try t070Set(field.fullyQualifiedName, .signature(UUID()))
        let unsigned = try await t070Run(command, bytes, session: session, revision: revision)
        XCTAssertEqual(unsigned.error?.code, .unsupportedContent)
        let signed = try await t070Run(command, T068Fixture.make(.signed))
        XCTAssertEqual(signed.error?.code, .fidelityRequiresReview)
    }

    #if T035_TEST_HOST
    func testT073SigningCandidatePreservesSelectedFieldAndFinalCoverage() throws {
        let bytes = t073UnsignedWriterFixture()
        let sourceHash = t070Hash(bytes)
        let (operation, source) = try t073SigningBinding(bytes, field: "Approval")
        try FormService.requireCertificateSigningEligibility(for: operation, source: source,
            in: bytes, manifest: t070Manifest) {}
        let signer = try t073EphemeralDetachedSigner()
        var signerInputs: [Data] = []
        let candidate = try FormService.makeCertificateSigningCandidate(for: operation, source: source,
            in: bytes, manifest: t070Manifest, byteLimit: 64 * 1024, safePoint: {}, signDetachedCMS: { covered in
                signerInputs.append(covered)
                return try signer(covered)
            })

        XCTAssertEqual(t070Hash(bytes), sourceHash)
        XCTAssertNotEqual(candidate, bytes)
        XCTAssertLessThanOrEqual(candidate.count, 64 * 1024)
        let original = try T035PDFSyntax(bytes)
        let output = try T035PDFSyntax(candidate, captureSignatureContents: true)
        let selected = T035PDFReference(object: 6, generation: 0)
        let before = try original.dictionary(.reference(selected))
        let after = try output.dictionary(.reference(selected))
        let valueKey = output.key("V")
        XCTAssertNil(before[valueKey])
        guard case .reference(let signature)? = after[valueKey] else { return XCTFail("Selected field has no signature") }
        XCTAssertEqual(after.filter { $0.key != valueKey }, before)
        var expectedTrailer = original.trailer
        expectedTrailer[output.key("Size")] = .number("10")
        XCTAssertEqual(output.trailer, expectedTrailer)
        for identifier in [1, 2, 3, 4, 5, 7, 8] {
            let reference = T035PDFReference(object: identifier, generation: 0)
            XCTAssertEqual(try output.object(reference), try original.object(reference), "Object \(identifier)")
        }

        let span = try XCTUnwrap(output.signatureContentsSpan(for: signature))
        let dictionary = try output.dictionary(.reference(signature))
        let range = try XCTUnwrap(dictionary[output.key("ByteRange")])
        XCTAssertEqual(try output.array(range).compactMap(output.integer),
                       [0, span.lowerBound, span.upperBound, candidate.count - span.upperBound])
        XCTAssertEqual(signerInputs, [Data(candidate[..<span.lowerBound]) + Data(candidate[span.upperBound...])])
        let verification = try SavedPDFSignatureVerifier.verify(candidate, fieldName: "Approval", fieldReference: selected,
            anchors: [], verificationDate: Date())
        XCTAssertEqual(verification.integrity, .valid)
        XCTAssertEqual(verification.trust, .notEvaluated)
    }

    func testT073SigningCandidateRefusesBeforeCallingSigner() throws {
        let original = t073UnsignedWriterFixture()
        let (operation, source) = try t073SigningBinding(original, field: "Approval")
        let stale = WorkerSourceDescriptor(operationID: source.operationID, sessionID: source.sessionID,
            revision: RevisionBinding(revisionID: RevisionID(rawValue: UUID()), contentHash: source.revision.contentHash),
            identity: source.identity, byteCount: source.byteCount)
        let readOnly = t073UnsignedWriterFixture(readOnly: true)
        let (readOnlyOperation, readOnlySource) = try t073SigningBinding(readOnly, field: "Approval")
        let (wrongOperation, wrongSource) = try t073SigningBinding(original, field: "Note")
        let variants: [(Data, OperationRequest, WorkerSourceDescriptor, Int64, OperationErrorCode)] = [
            (original, operation, stale, 64 * 1024, .revisionConflict),
            (t073UnsignedWriterFixture(note: "Revised"), operation, source, 64 * 1024, .sourceChanged),
            (readOnly, readOnlyOperation, readOnlySource, 64 * 1024, .permissionDenied),
            (original, wrongOperation, wrongSource, 64 * 1024, .unsupportedContent),
            (original, operation, source, Int64(original.count), .resourceLimit),
        ]
        for (bytes, request, descriptor, limit, code) in variants {
            XCTAssertThrowsError(try FormService.makeCertificateSigningCandidate(for: request, source: descriptor,
                in: bytes, manifest: t070Manifest, byteLimit: limit, safePoint: {}, signDetachedCMS: { _ in
                    XCTFail("Ineligible input reached the signer: \(code)")
                    return Data()
                })) { XCTAssertEqual(($0 as? OperationError)?.code, code) }
        }
    }

    func testT073SigningCandidateRejectsInvalidCMSAndHonorsCancellation() throws {
        let bytes = t073UnsignedWriterFixture()
        let sourceHash = t070Hash(bytes)
        let (operation, source) = try t073SigningBinding(bytes, field: "Approval")
        var signerCalls = 0
        XCTAssertThrowsError(try FormService.makeCertificateSigningCandidate(for: operation, source: source,
            in: bytes, manifest: t070Manifest, byteLimit: 64 * 1024, safePoint: {}, signDetachedCMS: { covered in
                XCTAssertFalse(covered.isEmpty)
                signerCalls += 1
                return Data([0x30, 0x00])
            })) { XCTAssertEqual(($0 as? OperationError)?.code, .verificationFailed) }
        XCTAssertEqual(signerCalls, 1)

        var cancelled = true
        func safePoint() throws { if cancelled { throw OperationError(code: .cancelled) } }
        XCTAssertThrowsError(try FormService.makeCertificateSigningCandidate(for: operation, source: source,
            in: bytes, manifest: t070Manifest, byteLimit: 64 * 1024, safePoint: safePoint, signDetachedCMS: { _ in
                XCTFail("Cancelled input reached the signer")
                return Data()
            })) { XCTAssertEqual(($0 as? OperationError)?.code, .cancelled) }
        cancelled = false
        XCTAssertThrowsError(try FormService.makeCertificateSigningCandidate(for: operation, source: source,
            in: bytes, manifest: t070Manifest, byteLimit: 64 * 1024, safePoint: safePoint, signDetachedCMS: { _ in
                cancelled = true
                return Data([0x30, 0x00])
            })) { XCTAssertEqual(($0 as? OperationError)?.code, .cancelled) }
        XCTAssertTrue(cancelled)
        XCTAssertEqual(t070Hash(bytes), sourceHash)
    }

    func testT073SigningCandidateCancelsDuringFinalVerification() throws {
        let bytes = t073UnsignedWriterFixture()
        let sourceHash = t070Hash(bytes)
        let (operation, source) = try t073SigningBinding(bytes, field: "Approval")
        let signer = try t073EphemeralDetachedSigner()
        var controlInput: Data?
        var controlCMS: Data?
        var writerCheckpoints = 0
        let candidate = try FormService.makeCertificateSigningCandidate(for: operation, source: source,
            in: bytes, manifest: t070Manifest, byteLimit: 64 * 1024, safePoint: {
                if controlCMS != nil { writerCheckpoints += 1 }
            }, signDetachedCMS: { covered in
                XCTAssertNil(controlInput)
                controlInput = covered
                let cms = try signer(covered)
                controlCMS = cms
                return cms
            })
        let expectedInput = try XCTUnwrap(controlInput)
        let cms = try XCTUnwrap(controlCMS)

        let original = try T035PDFSyntax(bytes)
        var graphParserCheckpoints = 0
        let graph = try T035PDFSyntax(candidate) { graphParserCheckpoints += 1 }
        let originalTableSize = try XCTUnwrap(original.trailer[original.key("Size")].flatMap(original.integer))
        let finalTableSize = try XCTUnwrap(graph.trailer[graph.key("Size")].flatMap(graph.integer))
        XCTAssertEqual(finalTableSize, originalTableSize + 1)
        let originalObjectCount = originalTableSize - 1
        let unchangedObjectCount = originalObjectCount - 1
        let finalObjectCount = finalTableSize - 1
        let graphComparisonCheckpoints = originalObjectCount + unchangedObjectCount + finalObjectCount
        let beforeVerifier = 1 + graphParserCheckpoints + graphComparisonCheckpoints + 1

        var verifierCheckpoints = 0
        let verification = try SavedPDFSignatureVerifier.verify(candidate, fieldName: "Approval",
            fieldReference: T035PDFReference(object: 6, generation: 0), anchors: [], verificationDate: Date()) {
                verifierCheckpoints += 1
            }
        XCTAssertEqual(verification.integrity, .valid)
        XCTAssertEqual(verification.trust, .notEvaluated)
        XCTAssertEqual(writerCheckpoints, beforeVerifier + verifierCheckpoints + 1,
                       "The writer must forward every final verifier checkpoint before its return check.")

        let verifierEntryCheckpoint = beforeVerifier + 1
        let firstVerifierParserCheckpoint = verifierEntryCheckpoint + 1
        XCTAssertGreaterThan(verifierCheckpoints, firstVerifierParserCheckpoint - beforeVerifier)
        var replaySignerCalls = 0
        var replayCheckpoints = 0
        var returnedCandidate: Data?
        do {
            returnedCandidate = try FormService.makeCertificateSigningCandidate(for: operation, source: source,
                in: bytes, manifest: t070Manifest, byteLimit: 64 * 1024, safePoint: {
                    guard replaySignerCalls > 0 else { return }
                    replayCheckpoints += 1
                    if replayCheckpoints == firstVerifierParserCheckpoint { throw OperationError(code: .cancelled) }
                }, signDetachedCMS: { covered in
                    XCTAssertEqual(covered, expectedInput)
                    replaySignerCalls += 1
                    return cms
                })
            XCTFail("The writer returned a candidate after cancellation was requested in final verification.")
        } catch {
            XCTAssertEqual((error as? OperationError)?.code, .cancelled)
        }
        XCTAssertEqual(replaySignerCalls, 1)
        XCTAssertEqual(replayCheckpoints, firstVerifierParserCheckpoint)
        XCTAssertNil(returnedCandidate)
        XCTAssertEqual(t070Hash(bytes), sourceHash)
    }

    private func t073EphemeralDetachedSigner() throws -> (Data) throws -> Data {
        let files = FileManager.default
        let executable = URL(fileURLWithPath: "/opt/homebrew/bin/openssl")
        guard files.isExecutableFile(atPath: executable.path) else {
            throw XCTSkip("The T073 fixture signer requires executable OpenSSL at \(executable.path).")
        }
        let home = ProcessInfo.processInfo.environment["HERMES_HOME"].flatMap { path in
            path.hasPrefix("/") ? URL(fileURLWithPath: path, isDirectory: true) : nil
        } ?? files.homeDirectoryForCurrentUser.appendingPathComponent(".hermes", isDirectory: true)
        let scratch = home.appendingPathComponent("cache/scratch", isDirectory: true)
        guard files.isWritableFile(atPath: scratch.path) else {
            throw XCTSkip("The T073 fixture signer requires writable Hermes scratch at \(scratch.path).")
        }

        return { covered in
            var template = scratch.appendingPathComponent("ldupdf-t073-signing.XXXXXX").path.utf8CString
            guard let path = template.withUnsafeMutableBufferPointer({ buffer in
                buffer.baseAddress.flatMap { mkdtemp($0) }.map { String(cString: $0) }
            }) else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno),
                              userInfo: [NSLocalizedDescriptionKey: "Could not create private T073 signer scratch."])
            }
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            defer {
                do { try files.removeItem(at: directory) }
                catch { XCTFail("Could not remove T073 signer scratch: \(error.localizedDescription)") }
            }

            let key = directory.appendingPathComponent("fixture-key.pem")
            guard files.createFile(atPath: key.path, contents: Data(), attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "Could not create private T073 fixture key file."])
            }
            try covered.write(to: directory.appendingPathComponent("covered.bin"))
            try self.t073RunOpenSSL(executable, in: directory, arguments: [
                "req", "-new", "-x509", "-newkey", "rsa:2048", "-noenc", "-sha256", "-days", "1", "-batch",
                "-config", "/dev/null", "-subj", "/CN=LDUPdf T073 Synthetic Fixture",
                "-keyout", "fixture-key.pem", "-out", "fixture-cert.pem",
            ])
            try self.t073RunOpenSSL(executable, in: directory, arguments: [
                "cms", "-sign", "-binary", "-md", "sha256", "-nosmimecap", "-in", "covered.bin",
                "-signer", "fixture-cert.pem", "-inkey", "fixture-key.pem", "-outform", "DER", "-out", "fixture.der",
                "-no-CAfile", "-no-CApath", "-no-CAstore",
            ])
            return try Data(contentsOf: directory.appendingPathComponent("fixture.der"))
        }
    }

    private func t073RunOpenSSL(_ executable: URL, in directory: URL, arguments: [String]) throws {
        let child = Process()
        child.executableURL = executable
        child.currentDirectoryURL = directory
        child.environment = ["OPENSSL_CONF": "/dev/null", "TMPDIR": directory.path]
        child.arguments = arguments
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        try child.run()
        child.waitUntilExit()
        guard child.terminationReason == .exit, child.terminationStatus == 0 else {
            throw NSError(domain: "T073FixtureOpenSSL", code: Int(child.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: "OpenSSL \(arguments.first ?? "command") did not complete for the T073 fixture.",
            ])
        }
    }

    private func t073UnsignedWriterFixture(readOnly: Bool = false, note: String = "Initial",
                                           replacements: [(String, String)] = [], extraObjects: [String] = []) -> Data {
        let appearance = "q 0 0 0 RG 1 1 118 18 re S Q"
        var objects = [
            "<< /Type /Catalog /Pages 2 0 R /AcroForm 5 0 R >>",
            "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 240 160] /Resources << >> /Annots [6 0 R 7 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 240 160] /Resources << >> >>",
            "<< /Fields [6 0 R 7 0 R] /NeedAppearances false >>",
            "<< /Type /Annot /Subtype /Widget /FT /Sig /T (Approval) /P 3 0 R /Rect [10 10 130 30] /Ff \(readOnly ? 1 : 0) >>",
            "<< /Type /Annot /Subtype /Widget /FT /Tx /T (Note) /P 3 0 R /Rect [10 40 130 60] /V (\(note)) /AP << /N 8 0 R >> >>",
            "<< /Type /XObject /Subtype /Form /BBox [0 0 120 20] /Resources << >> /Length \(appearance.utf8.count) >>\nstream\n\(appearance)\nendstream",
        ]
        for (original, replacement) in replacements {
            let matches = objects.indices.filter { objects[$0].contains(original) }
            XCTAssertEqual(matches.count, 1, original)
            for index in matches {
                objects[index] = objects[index].replacingOccurrences(of: original, with: replacement)
            }
        }
        objects.append(contentsOf: extraObjects)
        var pdf = Data("%PDF-1.7\n".utf8)
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.count)
            pdf.append(contentsOf: "\(index + 1) 0 obj\n\(object)\nendobj\n".utf8)
        }
        let start = pdf.count
        let size = offsets.count + 1
        pdf.append(contentsOf: "xref\n0 \(size)\n0000000000 65535 f \n".utf8)
        for offset in offsets { pdf.append(contentsOf: String(format: "%010lld 00000 n \n", Int64(offset)).utf8) }
        pdf.append(contentsOf: "trailer\n<< /Size \(size) /Root 1 0 R >>\nstartxref\n\(start)\n%%EOF\n".utf8)
        return pdf
    }

    func testT073SavedByteVerificationAcceptsSelectedField() throws {
        let result = try t073Verify(t073SignedFixture(), anchor: t073FixtureAnchor())
        XCTAssertEqual(result.integrity, .valid)
        XCTAssertEqual(result.trust, .trusted)
    }

    func testT073SavedByteVerificationCancelsDuringParsing() throws {
        let bytes = try t073SignedFixture()
        let anchor = try t073FixtureAnchor()
        var parserCheckpoints = 0
        _ = try T035PDFSyntax(bytes, captureSignatureContents: true) { parserCheckpoints += 1 }
        XCTAssertGreaterThan(parserCheckpoints, 1)

        var checkpoints = 0
        XCTAssertThrowsError(try t073Verify(bytes, anchor: anchor) {
            checkpoints += 1
            if checkpoints == parserCheckpoints { throw OperationError(code: .cancelled) }
        }) { error in
            XCTAssertEqual((error as? OperationError)?.code, .cancelled)
        }
        XCTAssertEqual(checkpoints, parserCheckpoints)
    }

    func testT073SavedByteVerificationRejectsCoveredByteChange() throws {
        var bytes = try t073SignedFixture()
        let range = try XCTUnwrap(bytes.range(of: Data("/Subject (Calibration A)".utf8)))
        let replacement = Data("/Subject (Calibration B)".utf8)
        XCTAssertEqual(range.count, replacement.count)
        bytes.replaceSubrange(range, with: replacement)
        let result = try t073Verify(bytes, anchor: t073FixtureAnchor())
        XCTAssertEqual(result.integrity, .invalid)
        XCTAssertEqual(result.trust, .notEvaluated)
    }

    func testT073SavedByteVerificationSeparatesTrustFromIntegrity() throws {
        let anchor = try t073PublicAnchor("unrelated-root.pem",
            hash: "f5d47e3cc853c25d79103e4a53a0ee7a86dc27924f22f61b0efdc8542ef16488")
        let result = try t073Verify(t073SignedFixture(), anchor: anchor)
        XCTAssertEqual(result.integrity, .valid)
        XCTAssertEqual(result.trust, .untrusted)
    }

    func testT073SavedByteVerificationRejectsWrongFieldOrUnsignedSuffix() throws {
        var bytes = try t073SignedFixture()
        let anchor = try t073FixtureAnchor()
        let blank = try t073Verify(bytes, anchor: anchor, fieldName: "T073UnsignedControl", object: 10)
        XCTAssertEqual(blank.integrity, .invalid)
        XCTAssertEqual(blank.trust, .notEvaluated)
        let mismatched = try t073Verify(bytes, anchor: anchor, fieldName: "T073UnsignedControl")
        XCTAssertEqual(mismatched.integrity, .invalid)
        XCTAssertEqual(mismatched.trust, .notEvaluated)

        bytes.append(0x0a)
        let suffix = try t073Verify(bytes, anchor: anchor)
        XCTAssertEqual(suffix.integrity, .invalid)
        XCTAssertEqual(suffix.trust, .notEvaluated)
    }

    func testT073SignatureCaptureBoundsNestedObjectLoading() throws {
        let payload = "BT /Helv 12 Tf 26 334 Td (T068 PAGE ONE) Tj ET"
        let length = payload.utf8.count
        let bytes = try t070InventoryVariant(
            "<< /Length \(length)  >>\nstream\n\(payload)\nendstream",
            "<< /Length 32 0 R >>\nstream\n\(payload)\nendstream",
            extraObjects: ["32 0 obj\n\(length)\nendobj\n"])
        XCTAssertNoThrow(try T035PDFSyntax(bytes))
        XCTAssertNoThrow(try T035PDFSyntax(bytes, captureSignatureContents: true))
        XCTAssertNoThrow(try T035PDFSyntax(bytes, captureSignatureContents: true, signatureObjectLoadingLimit: 2))
        XCTAssertThrowsError(try T035PDFSyntax(bytes, captureSignatureContents: true, signatureObjectLoadingLimit: 1)) {
            XCTAssertEqual(($0 as? OperationError)?.code, .unsupportedContent)
        }
    }

    private func t073Verify(_ bytes: Data, anchor: SecCertificate, fieldName: String = "T073FixtureSignature",
                            object: Int = 6, safePoint: @escaping () throws -> Void = {}) throws -> SavedPDFSignatureVerifier.Result {
        try SavedPDFSignatureVerifier.verify(bytes, fieldName: fieldName,
            fieldReference: T035PDFReference(object: object, generation: 0), anchors: [anchor],
            verificationDate: Date(timeIntervalSince1970: 1_795_771_402), safePoint: safePoint)
    }

    private func t073SignedFixture() throws -> Data {
        try t073PinnedFixture("signed-fixture.pdf",
            hash: "8bec8c2879b863de1640e123891f2885fa17763029e09e36b58b0c45dc476e0e")
    }

    private func t073FixtureAnchor() throws -> SecCertificate {
        try t073PublicAnchor("fixture-root.pem",
            hash: "e94e8fcc2f89cdb9f020506ff93d6641b10ac787c9ccfab53c7e8aa6263c18f9")
    }

    private func t073PublicAnchor(_ fileName: String, hash: String) throws -> SecCertificate {
        let bytes = try t073PinnedFixture(fileName, hash: hash)
        let lines = String(decoding: bytes, as: UTF8.self).split(whereSeparator: \.isNewline)
        XCTAssertEqual(lines.first, "-----BEGIN CERTIFICATE-----")
        XCTAssertEqual(lines.last, "-----END CERTIFICATE-----")
        let der = try XCTUnwrap(Data(base64Encoded: lines.dropFirst().dropLast().joined()))
        return try XCTUnwrap(SecCertificateCreateWithData(nil, der as CFData))
    }

    private func t073PinnedFixture(_ fileName: String, hash: String) throws -> Data {
        let repository = (0..<5).reduce(URL(fileURLWithPath: #filePath)) { url, _ in
            url.deletingLastPathComponent()
        }
        let directory = repository.appendingPathComponent("Documentation/Evidence/T073/local-signing-fixture",
            isDirectory: true)
        let bytes = try Data(contentsOf: directory.appendingPathComponent(fileName))
        return try XCTUnwrap(t070Hash(bytes) == hash ? bytes : nil, "Fixture SHA-256 mismatch: \(fileName)")
    }

    func testT073EmbeddedWorkerPreparesCertificateSigningReadOnly() async throws {
        let bytes = t073UnsignedWriterFixture()
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("t073-signing-preparation-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let sourceURL = directory.appendingPathComponent("source.pdf")
        try bytes.write(to: sourceURL, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: sourceURL.path)
        let sourceFD = Darwin.open(sourceURL.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard sourceFD >= 0 else { throw OperationError(code: .verificationFailed) }
        let source = FileHandle(fileDescriptor: sourceFD, closeOnDealloc: true)
        defer { try? source.close() }

        let preparation = try CertificateSigningPreparation(field: "Approval")
        let binding = RevisionBinding(revisionID: RevisionID(rawValue: UUID()), contentHash: t070Hash(bytes))
        let operation = OperationRequest(operationID: UUID(), sessionID: SessionID(rawValue: UUID()),
            expectedRevisionID: binding.revisionID, command: .forms(command: .prepareCertificateSigning(preparation)),
            idempotencyKey: UUID())
        let descriptor = WorkerSourceDescriptor(operationID: operation.operationID, sessionID: operation.sessionID,
            revision: binding, identity: SourceIdentity(resourceIdentifier: try t070Identity(sourceFD), contentHash: binding.contentHash),
            byteCount: Int64(bytes.count))
        let transport = WorkerTransportRequest(schemaVersion: 1, operation: operation, sources: [descriptor],
            stage: .readOnlyCorrelation(UUID()))
        let request = FoundationStageRequest(transport: transport, manifest: t070Manifest, phase: .formSigningPreparation)
        let client = DocumentWorkerClient()
        defer { client.close() }
        let outcome: Result<FoundationStageReply, any Error>
        do {
            outcome = .success(try await client.execute(request, credential: nil, sources: [source], stages: []))
        } catch {
            outcome = .failure(error)
        }
        XCTAssertEqual(try Data(contentsOf: sourceURL), bytes)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [sourceURL.lastPathComponent])
        XCTAssertTrue(client.foundationDrained)
        let reply = try outcome.get()
        XCTAssertNil(reply.error)
        XCTAssertEqual(reply.signingEligibility, FoundationSigningEligibility(field: preparation.field, eligible: true))
        XCTAssertEqual(reply.operationID, operation.operationID)
        XCTAssertEqual(reply.sessionID, operation.sessionID)
        XCTAssertEqual(reply.revision, binding)
        XCTAssertEqual(reply.cleanup, FoundationStageCleanup(operationID: operation.operationID,
            stageID: transport.stage.stageID, received: 1, closed: 1))
        XCTAssertNil(reply.inspection)
        XCTAssertNil(reply.stage)
    }

    #if DEBUG
    func testT073EmbeddedWorkerCancellationDuringSigningPreparationDrainSuppressesEligibility() async throws {
        let bytes = t073UnsignedWriterFixture()
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("t073-preparation-drain-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let sourceURL = directory.appendingPathComponent("source.pdf")
        try bytes.write(to: sourceURL, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: sourceURL.path)
        let sourceFD = Darwin.open(sourceURL.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard sourceFD >= 0 else { throw OperationError(code: .verificationFailed) }
        let source = FileHandle(fileDescriptor: sourceFD, closeOnDealloc: true)
        defer { try? source.close() }

        let (operation, descriptor) = try t073SigningBinding(bytes, field: "Approval",
            resourceIdentifier: t070Identity(sourceFD))
        let transport = WorkerTransportRequest(schemaVersion: 1, operation: operation, sources: [descriptor],
            stage: .readOnlyCorrelation(UUID()))
        let request = FoundationStageRequest(transport: transport, manifest: t070Manifest, phase: .formSigningPreparation)
        let client = DocumentWorkerClient()
        defer { client.close() }

        let cleanupReached = expectation(description: "Accepted preparation reply is draining the host descriptor")
        let cleanupRelease = AsyncStream<Void>.makeStream()
        defer { cleanupRelease.continuation.finish() }
        client.pauseNextSigningPreparationCleanupForQualification {
            cleanupReached.fulfill()
            for await _ in cleanupRelease.stream {}
        }
        let pending = Task { @MainActor in
            try await client.execute(request, credential: nil, sources: [source], stages: [])
        }
        let reached = await XCTWaiter.fulfillment(of: [cleanupReached], timeout: 10)
        pending.cancel()
        cleanupRelease.continuation.finish()
        let outcome = await pending.result
        XCTAssertEqual(reached, .completed)
        XCTAssertTrue(client.foundationDrained)
        let observed = try client.qualificationSnapshot()
        XCTAssertEqual(observed.submittedJobs, 1)
        XCTAssertEqual(observed.terminalResumptions, 1)
        XCTAssertEqual(observed.duplicatedHandleCount, 1)
        XCTAssertEqual(observed.closedHandleCount, 1)
        XCTAssertEqual(observed.closeFailureCount, 0)
        XCTAssertEqual(observed.ownedHandleCount, 0)
        XCTAssertEqual(observed.activeConnectionCount, 0)
        XCTAssertNotEqual(Darwin.fcntl(sourceFD, F_GETFD), -1)
        XCTAssertEqual(try Data(contentsOf: sourceURL), bytes)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [sourceURL.lastPathComponent])
        guard reached == .completed else { return }
        switch outcome {
        case .success(let reply):
            XCTFail("Expected cancellation during host drain, got eligibility \(String(describing: reply.signingEligibility)) and error \(String(describing: reply.error))")
        case .failure(let error):
            XCTAssertEqual((error as? OperationError)?.code, .cancelled)
        }
    }
    #endif

    func testT073SigningEligibilityAcceptsEmptyField() async throws {
        try t073RequireEligibility(t073UnsignedWriterFixture(), field: "Approval")
    }

    func testT073SigningPreparationRefusesHierarchicalWriterInput() throws {
        let bytes = try t073InheritedSignatureFixture(flags: "0", value: "null")
        let (operation, source) = try t073SigningBinding(bytes, field: "approval.initials")
        var signerCalls = 0
        XCTAssertThrowsError(try FormService.makeCertificateSigningCandidate(for: operation, source: source,
            in: bytes, manifest: t070Manifest, byteLimit: 64 * 1024, safePoint: {}, signDetachedCMS: { _ in
                signerCalls += 1
                return Data()
            })) { XCTAssertEqual(($0 as? OperationError)?.code, .unsupportedContent) }
        XCTAssertEqual(signerCalls, 0)
        XCTAssertThrowsError(try FormService.requireCertificateSigningEligibility(for: operation, source: source,
            in: bytes, manifest: t070Manifest) {}, "Preparation must not mark a writer-unsupported form ready") {
            XCTAssertEqual(($0 as? OperationError)?.code, .unsupportedContent)
        }
    }

    func testT073SigningEligibilityResolvesInheritedValueAndFlags() throws {
        let writable = try t073InheritedSignatureFixture(flags: "0", value: "null")
        let readOnly = try t073InheritedSignatureFixture(flags: "1", value: "null")
        for (bytes, isReadOnly) in [(writable, false), (readOnly, true)] {
            let revision = RevisionBinding(revisionID: RevisionID(rawValue: UUID()), contentHash: t070Hash(bytes))
            let inventory = try FormService.inventory(bytes, revision: revision, manifest: t070Manifest, safePoint: {})
            let field = try XCTUnwrap(inventory.fields.first { $0.fullyQualifiedName == "approval.initials" })
            XCTAssertEqual(field.type, .signature)
            XCTAssertEqual(field.flags.readOnly, isReadOnly)
            XCTAssertNil(field.currentValue)
            XCTAssertEqual(field.widgets.map(\.pageID), [t070Manifest.pageIDs[0]])
            XCTAssertEqual(inventory.fields.first { $0.fullyQualifiedName == "person.name" }?.currentValue, .text("Before"))
        }

        let populated = try t073InheritedSignatureFixture(flags: "0", value: "<< >>")
        XCTAssertThrowsError(try t073RequireEligibility(populated, field: "approval.initials")) {
            XCTAssertEqual(($0 as? OperationError)?.code, .fidelityRequiresReview)
        }
        XCTAssertThrowsError(try t073RequireEligibility(readOnly, field: "approval.initials")) {
            XCTAssertEqual(($0 as? OperationError)?.code, .permissionDenied)
        }
    }

    func testT073SigningEligibilityRefusesWrongFieldAndOwnership() async throws {
        let bytes = T068Fixture.make(.plain)
        for name in ["missing", "Initials", "person.name"] {
            XCTAssertThrowsError(try t073RequireEligibility(bytes, field: name)) {
                XCTAssertEqual(($0 as? OperationError)?.code, .unsupportedContent, name)
            }
        }
        let wrongPage = try t070InventoryVariant("/NM (T068-initials) /P 3 0 R", "/NM (T068-initials) /P 4 0 R")
        XCTAssertThrowsError(try t073RequireEligibility(wrongPage)) {
            XCTAssertEqual(($0 as? OperationError)?.code, .unsupportedContent)
        }
        let duplicate = try t070InventoryVariant(t073SecondSignatureField + [("/T (certification)", "/T (initials)")])
        XCTAssertThrowsError(try t073RequireEligibility(duplicate)) {
            XCTAssertEqual(($0 as? OperationError)?.code, .unsupportedContent)
        }
    }

    func testT073SigningEligibilityRefusesPopulatedSignatureElsewhere() async throws {
        let empty = t073UnsignedWriterFixture(replacements: [
            ("/Fields [6 0 R 7 0 R]", "/Fields [6 0 R 7 0 R 9 0 R]"),
            ("/Annots [6 0 R 7 0 R]", "/Annots [6 0 R 7 0 R 9 0 R]")
        ], extraObjects: [
            "<< /Type /Annot /Subtype /Widget /FT /Sig /T (Certification) /P 3 0 R /Rect [10 70 130 90] >>"
        ])
        try t073RequireEligibility(empty, field: "Approval")
        let populated = try t070InventoryVariant(t073SecondSignatureField + [("29 0 obj\nnull", "29 0 obj\n<< >>")])
        let unregistered = try t070InventoryVariant([
            ("/T (certification) /V 29 0 R", "/T (certification)"),
            ("29 0 obj\nnull", "29 0 obj\n<< /Type /Sig >>")
        ])
        for bytes in [populated, unregistered, T068Fixture.make(.signed)] {
            XCTAssertThrowsError(try t073RequireEligibility(bytes)) {
                XCTAssertEqual(($0 as? OperationError)?.code, .fidelityRequiresReview)
            }
        }
    }

    func testT073SigningEligibilityRefusesRestrictions() async throws {
        let selection = "/FT /Sig /T (Approval)"
        let appearance = "/NeedAppearances false"
        let permittedFlags = t073UnsignedWriterFixture(replacements: [(appearance, "\(appearance) /SigFlags 1")])
        try t073RequireEligibility(permittedFlags, field: "Approval")
        for (original, replacement) in [
            (selection, "\(selection) /SV << >>"),
            (selection, "\(selection) /Lock << >>"),
            (appearance, "\(appearance) /SigFlags 3"),
            ("/AcroForm 5 0 R", "/AcroForm 5 0 R /Perms << /DocMDP << >> >>")
        ] {
            let bytes = t073UnsignedWriterFixture(replacements: [(original, replacement)])
            XCTAssertThrowsError(try t073RequireEligibility(bytes, field: "Approval")) {
                XCTAssertEqual(($0 as? OperationError)?.code, .fidelityRequiresReview, replacement)
            }
        }
        for kind in [T068Fixture.Kind.action, .script, .xfa, .needsAppearances] {
            XCTAssertThrowsError(try t073RequireEligibility(T068Fixture.make(kind))) {
                XCTAssertEqual(($0 as? OperationError)?.code, .unsupportedContent)
            }
        }
    }

    func testT073SigningEligibilityRefusesExternalStreamMetadata() async throws {
        func fixture(metadata: String = "") -> Data {
            t073UnsignedWriterFixture(extraObjects: [
                "<< /Length 0\(metadata) >>\nstream\n\nendstream"
            ])
        }

        try t073RequireEligibility(fixture(), field: "Approval")
        for metadata in ["/F << >>", "/FFilter /FlateDecode", "/FDecodeParms << >>"] {
            let bytes = fixture(metadata: " \(metadata)")
            _ = try T035PDFSyntax(bytes)
            XCTAssertThrowsError(try t073RequireEligibility(bytes, field: "Approval"), metadata) {
                XCTAssertEqual(($0 as? OperationError)?.code, .unsupportedContent, metadata)
            }
        }
    }

    func testT073SigningEligibilityRefusesPresentationStepMetadata() async throws {
        try t073RequireEligibility(t073UnsignedWriterFixture(), field: "Approval")
        let annots = "/Annots [6 0 R 7 0 R]"
        let bytes = t073UnsignedWriterFixture(replacements: [(annots, "\(annots) /PresSteps << >>")])
        _ = try T035PDFSyntax(bytes)
        XCTAssertThrowsError(try t073RequireEligibility(bytes, field: "Approval")) {
            XCTAssertEqual(($0 as? OperationError)?.code, .unsupportedContent)
        }
    }

    func testT073SigningEligibilityRefusesMalformedUTF16FieldNames() async throws {
        let original = "/FT /Sig /T (Approval)"
        let encodings: [(label: String, bom: String, encoding: String.Encoding, unpairedSurrogate: String)] = [
            ("UTF-16BE", "FEFF", .utf16BigEndian, "D800"),
            ("UTF-16LE", "FFFE", .utf16LittleEndian, "00D8")
        ]
        try t073RequireEligibility(t073UnsignedWriterFixture(), field: "Approval")
        for (label, bom, encoding, unpairedSurrogate) in encodings {
            let nameBytes = try XCTUnwrap("Approval".data(using: encoding))
            let name = bom + nameBytes.map { String(format: "%02X", $0) }.joined()

            for (defect, suffix) in [("partial code unit", "00"), ("unpaired surrogate", unpairedSurrogate)] {
                let bytes = t073UnsignedWriterFixture(replacements: [(original, "/FT /Sig /T <\(name)\(suffix)>")])
                _ = try T035PDFSyntax(bytes)
                let example = "\(label) \(defect)"
                XCTAssertThrowsError(try t073RequireEligibility(bytes, field: "Approval"), example) {
                    XCTAssertEqual(($0 as? OperationError)?.code, .unsupportedContent, example)
                }
            }
        }
    }

    func testT073SigningEligibilityRefusesStaleBindingAndCancellation() async throws {
        let bytes = t073UnsignedWriterFixture()
        let (operation, source) = try t073SigningBinding(bytes, field: "Approval")
        try FormService.requireCertificateSigningEligibility(for: operation, source: source, in: bytes, manifest: t070Manifest) {}
        let stale = [
            (UUID(), source.sessionID, source.revision),
            (source.operationID, SessionID(rawValue: UUID()), source.revision),
            (source.operationID, source.sessionID, RevisionBinding(revisionID: RevisionID(rawValue: UUID()),
                contentHash: source.revision.contentHash))
        ]
        for (operationID, sessionID, revision) in stale {
            let mismatch = WorkerSourceDescriptor(operationID: operationID, sessionID: sessionID, revision: revision,
                identity: source.identity, byteCount: source.byteCount)
            XCTAssertThrowsError(try FormService.requireCertificateSigningEligibility(for: operation, source: mismatch,
                in: bytes, manifest: t070Manifest) {}) {
                XCTAssertEqual(($0 as? OperationError)?.code, .revisionConflict)
            }
        }
        let changed = t073UnsignedWriterFixture(note: "Revised")
        XCTAssertEqual(changed.count, bytes.count)
        try t073RequireEligibility(changed, field: "Approval")
        XCTAssertThrowsError(try FormService.requireCertificateSigningEligibility(for: operation, source: source,
            in: changed, manifest: t070Manifest) {}) {
            XCTAssertEqual(($0 as? OperationError)?.code, .sourceChanged)
        }
        XCTAssertThrowsError(try FormService.requireCertificateSigningEligibility(for: operation, source: source,
            in: bytes, manifest: t070Manifest) { throw OperationError(code: .cancelled) }) {
            XCTAssertEqual(($0 as? OperationError)?.code, .cancelled)
        }
    }

    private var t073SecondSignatureField: [(String, String)] {
        [("17 0 R 18 0 R] /DR", "17 0 R 18 0 R 28 0 R] /DR"), ("/Annots [11 0 R]", "/Annots [11 0 R 28 0 R]")]
    }

    private func t073InheritedSignatureFixture(flags: String, value: String) throws -> Data {
        try t070InventoryVariant([
            ("/FT /Sig /T (initials)", "/Parent 32 0 R /T (initials)"),
            ("17 0 R 18 0 R] /DR", "17 0 R 32 0 R] /DR")
        ], extraObjects: [
            "32 0 obj\n<< /FT /Sig /T (approval) /Kids [18 0 R] /Ff 33 0 R /V 34 0 R >>\nendobj\n",
            "33 0 obj\n\(flags)\nendobj\n",
            "34 0 obj\n\(value)\nendobj\n"
        ])
    }

    private func t073SigningBinding(_ bytes: Data, field: String, resourceIdentifier: Data = Data([1])) throws
        -> (OperationRequest, WorkerSourceDescriptor) {
        let revision = RevisionBinding(revisionID: RevisionID(rawValue: UUID()), contentHash: t070Hash(bytes))
        let operation = OperationRequest(operationID: UUID(), sessionID: SessionID(rawValue: UUID()),
            expectedRevisionID: revision.revisionID, command: .forms(command: .prepareCertificateSigning(try .init(field: field))),
            idempotencyKey: UUID())
        let source = WorkerSourceDescriptor(operationID: operation.operationID, sessionID: operation.sessionID, revision: revision,
            identity: .init(resourceIdentifier: resourceIdentifier, contentHash: revision.contentHash), byteCount: Int64(bytes.count))
        return (operation, source)
    }

    private func t073RequireEligibility(_ bytes: Data, field: String = "initials") throws {
        let (operation, source) = try t073SigningBinding(bytes, field: field)
        try FormService.requireCertificateSigningEligibility(for: operation, source: source, in: bytes, manifest: t070Manifest) {}
    }
    #endif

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

    private func t070OnlyAnnotation(_ result: T070Result) throws -> FormsAnnotationChoice {
        XCTAssertNil(result.error)
        let catalog = try XCTUnwrap(result.reply?.formInventory?.flattenAnnotations)
        XCTAssertTrue(catalog.isComplete)
        XCTAssertEqual(catalog.choices.count, 1)
        let choice = try XCTUnwrap(catalog.choices.first)
        XCTAssertEqual(choice.target.pageID, t070Manifest.pageIDs[0])
        XCTAssertEqual(choice.ordinal, 1)
        XCTAssertEqual(choice.bounds, PDFRect(x: 215, y: 260, width: 32, height: 32))
        XCTAssertNil(result.reply?.stage)
        XCTAssertEqual(result.reply?.cleanup?.received, 1)
        return choice
    }

    private func t070InventoryVariant(_ original: String, _ replacement: String, extraObjects: [String] = []) throws -> Data {
        try t070InventoryVariant([(original, replacement)], extraObjects: extraObjects)
    }

    private func t070InventoryVariant(_ replacements: [(String, String)], extraObjects: [String] = []) throws -> Data {
        let fixture = String(decoding: T068Fixture.make(.plain), as: UTF8.self)
        let xref = try XCTUnwrap(fixture.range(of: "\nxref\n"))
        var body = String(fixture[...xref.lowerBound])
        for (original, replacement) in replacements {
            XCTAssertEqual(body.components(separatedBy: original).count, 2)
            let match = try XCTUnwrap(body.range(of: original))
            body.replaceSubrange(match, with: replacement)
        }
        body += extraObjects.joined()
        let objectHeaders = try NSRegularExpression(pattern: #"(?m)^([0-9]+) 0 obj$"#)
        let offsets = try objectHeaders.matches(in: body, range: NSRange(body.startIndex..<body.endIndex, in: body)).map { header in
            let range = try XCTUnwrap(Range(header.range, in: body))
            return body[..<range.lowerBound].utf8.count
        }
        XCTAssertEqual(offsets.count, 31 + extraObjects.count)
        let start = body.utf8.count
        body += "xref\n0 \(offsets.count + 1)\n0000000000 65535 f \n"
        for offset in offsets { body += String(format: "%010d 00000 n \n", offset) }
        body += "trailer\n<< /Size \(offsets.count + 1) /Root 1 0 R >>\nstartxref\n\(start)\n%%EOF\n"
        return Data(body.utf8)
    }

    #if DEBUG
    private func t070WaitForHeldInventory(_ client: DocumentWorkerClient, _ operationID: UUID) async throws {
        for _ in 0..<240 {
            do {
                if let held = try await client.controlFoundationForQualification(operationID, action: "observe"), held.phase == .nativeHeld {
                    XCTAssertEqual(held.watchdogKind, .standard)
                    XCTAssertEqual(held.watchdogGeneration, 0)
                    XCTAssertFalse(client.foundationDrained)
                    return
                }
            } catch let error as OperationError where error.code == .resourceLimit {}
            try await Task.sleep(for: .milliseconds(20))
        }
        throw OperationError(code: .verificationFailed)
    }
    #endif

    private func t070Run(_ command: FormCommand, _ bytes: Data, session: SessionID = SessionID(rawValue: UUID()),
                         revision: RevisionID = RevisionID(rawValue: UUID()), stale: Bool = false,
                         cancelInventory: Bool = false) async throws -> T070Result {
        try await t070Execute(.forms(command: command), bytes, session: session, revision: revision, stale: stale,
                              phase: command == .inventory ? .formInventory : .formSetValue, cancelInventory: cancelInventory)
    }

    private func t070Flatten(_ target: FlattenTarget, _ bytes: Data) async throws -> T070Result {
        let revision = RevisionID(rawValue: UUID())
        let consent = try FlattenConsent(selection: [target], revisionID: revision, acknowledgedLoss: .editability)
        let command = try FlattenSelectionCommand(selection: [target], consent: consent)
        return try await t070Execute(.flatten(command), bytes, session: SessionID(rawValue: UUID()), revision: revision,
                                     phase: .selectiveFlatten)
    }

    private func t070Execute(_ command: DocumentCommand, _ bytes: Data, session: SessionID, revision: RevisionID,
                             stale: Bool = false, phase: FoundationStagePhase, cancelInventory: Bool = false) async throws -> T070Result {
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
            command: command, idempotencyKey: UUID())
        let descriptor = WorkerSourceDescriptor(operationID: operation.operationID, sessionID: session, revision: binding,
            identity: SourceIdentity(resourceIdentifier: try t070Identity(sourceFD), contentHash: binding.contentHash),
            byteCount: Int64(bytes.count))
        let transport = WorkerTransportRequest(schemaVersion: 1, operation: operation, sources: [descriptor],
            stage: .init(stageID: UUID(), resourceIdentifier: try t070Identity(stageFD),
                byteLimit: WorkerTransportCodec.maximumStageBytes))
        let readOnly = phase == .formInventory
        let request = FoundationStageRequest(transport: transport, manifest: t070Manifest, phase: phase)
        let client = DocumentWorkerClient()
        var reply: FoundationStageReply?, error: OperationError?
        do {
            #if DEBUG
            if cancelInventory {
                client.armFoundationForQualification(.nativeEntered)
                let work = Task { try await client.execute(request, credential: nil, sources: [source], stages: []) }
                do { try await t070WaitForHeldInventory(client, operation.operationID) }
                catch {
                    _ = try? await client.controlFoundationForQualification(operation.operationID, action: "release")
                    _ = try? await work.value
                    throw error
                }
                work.cancel()
                reply = try await work.value
            } else {
                reply = try await client.execute(request, credential: nil, sources: [source], stages: readOnly ? [] : [stage])
            }
            #else
            reply = try await client.execute(request, credential: nil, sources: [source], stages: readOnly ? [] : [stage])
            #endif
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
