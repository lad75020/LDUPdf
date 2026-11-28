import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

@MainActor final class T072SelectiveFlattenServiceTests: XCTestCase {
    private let t072Manifest = PageManifest(pageIDs: (0..<2).map { _ in PageID(rawValue: UUID()) })
    private let t072Revision = RevisionID(rawValue: UUID())

    func testT072WidgetFlattenPreservesOtherFields() async throws {
        let source = t072TextOnlyFixture()
        let result = try await t072Run(source, [t072Widget(source)])
        let document = try t072Candidate(result)
        let first = try XCTUnwrap(document.page(at: 0))
        XCTAssertFalse(first.annotations.contains { $0.value(forAnnotationKey: .name) as? String == "T068-person" })
        XCTAssertTrue(first.annotations.contains { $0.value(forAnnotationKey: .name) as? String == "T068-accepted" })
        XCTAssertTrue(first.annotations.contains { $0.value(forAnnotationKey: .name) as? String == T068Fixture.squareID })
        let office = try XCTUnwrap(document.page(at: 1)?.annotations.first { $0.value(forAnnotationKey: .name) as? String == "T068-office" })
        XCTAssertEqual(office.widgetStringValue, "Read Only")

        let rect = try XCTUnwrap(T068Fixture.widgets.first { $0.id == "T068-person" }).rect
        let original = try XCTUnwrap(PDFDocument(data: source))
        let originalPage = try XCTUnwrap(original.page(at: 0)?.pageRef)
        let flattenedPage = try XCTUnwrap(first.pageRef)
        XCTAssertFalse(try t072PageContentHasInk(originalPage, in: rect), "The source page content has no ink in the widget rect")
        XCTAssertTrue(try t072PageContentHasInk(flattenedPage, in: rect), "The flattened widget must paint into page content")
    }

    func testT072WidgetBackgroundFillFlattens() async throws {
        let source = T068Fixture.make(.plain)
        let result = try await t072Run(source, [t072Widget(source)])
        let flattened = try t072Candidate(result)
        let original = try XCTUnwrap(PDFDocument(data: source))
        XCTAssertEqual(flattened.pageCount, original.pageCount)
        for pageIndex in 0..<original.pageCount {
            let before = try XCTUnwrap(original.page(at: pageIndex)).annotations.filter {
                $0.value(forAnnotationKey: .name) as? String != "T068-person"
            }
            let after = try XCTUnwrap(flattened.page(at: pageIndex)).annotations
            let beforeNames = before.compactMap { $0.value(forAnnotationKey: .name) as? String }
            let afterNames = after.compactMap { $0.value(forAnnotationKey: .name) as? String }
            XCTAssertEqual(after.count, before.count)
            XCTAssertEqual(afterNames.sorted(), beforeNames.sorted())
            for survivor in before {
                let name = try XCTUnwrap(survivor.value(forAnnotationKey: .name) as? String)
                let retained = try XCTUnwrap(after.first { $0.value(forAnnotationKey: .name) as? String == name })
                XCTAssertEqual(retained.fieldName, survivor.fieldName, name)
                XCTAssertEqual(retained.widgetStringValue, survivor.widgetStringValue, name)
            }
        }

        let rect = try XCTUnwrap(T068Fixture.widgets.first { $0.id == "T068-person" }).rect
        let originalPage = try XCTUnwrap(original.page(at: 0)?.pageRef)
        let flattenedPage = try XCTUnwrap(flattened.page(at: 0)?.pageRef)
        XCTAssertFalse(try t072PageContentHasInk(originalPage, in: rect))
        XCTAssertTrue(try t072PageContentHasInk(flattenedPage, in: rect))

        let reference = try XCTUnwrap(PDFDocument(data: T068Fixture.make(.storedReference)))
        let referencePage = try XCTUnwrap(reference.page(at: 0)?.pageRef)
        let sample = CGRect(x: rect.maxX - 8, y: rect.minY + 8, width: 2, height: 2)
        let expected = try t072PageContentRGB(referencePage, in: sample)
        XCTAssertLessThan(expected[0], expected[1])
        XCTAssertLessThan(expected[1], expected[2])
        XCTAssertEqual(try t072PageContentRGB(flattenedPage, in: sample), expected)
        withExtendedLifetime(reference) {}
    }

    func testT105PartialBackgroundMustUnderlieVisibleGlyphs() async throws {
        let whiteText = "1 g BT /Helv 12 Tf 4 7 Td (Before) Tj ET"
        let covered = T068Fixture.make(.plain, personAppearancePayload: "0 g 0 0 85 24 re f \(whiteText)")
        let accepted = try await t072Run(covered, [t072Widget(covered)])
        _ = try t072Candidate(accepted)

        let uncovered = T068Fixture.make(.plain, personAppearancePayload: "0 g 90 0 50 24 re f \(whiteText)")
        _ = try await t072Run(uncovered, [t072Widget(uncovered)], unsupportedCase: "white glyphs outside the painted rectangle")

        let sameRenderedColour = T068Fixture.make(.plain, personAppearancePayload:
            "0.5 g 0 0 140 24 re f 0.500001 g BT /Helv 12 Tf 4 7 Td (Before) Tj ET")
        _ = try await t072Run(sameRenderedColour, [t072Widget(sameRenderedColour)], unsupportedCase: "distinct operands, same rendered colour")
    }

    func testT072WidgetRefusesUnsupportedBackgroundPaint() async throws {
        let text = "0 g BT /Helv 12 Tf 4 7 Td (Before) Tj ET"
        let fill = "0.5 g 0 0 140 24 re f"
        let shading = "<< /ShadingType 2 /ColorSpace /DeviceGray /Coords [0 0 140 24] /Function << /FunctionType 2 /Domain [0 1] /C0 [0] /C1 [1] /N 1 >> >>"
        let cases: [(name: String, payload: String, resources: String)] = [
            ("border stroke", "0.5 g 0 0 140 24 re S \(text)", ""),
            ("even-odd fill", "0.5 g 0 0 140 24 re f* \(text)", ""),
            ("fill and stroke", "0.5 g 0 0 140 24 re B \(text)", ""),
            ("two fills", "\(fill) 0.6 g 2 2 136 20 re f \(text)", ""),
            ("fill after text", "\(text) \(fill)", ""),
            ("fill inside text", "BT \(fill) /Helv 12 Tf 4 7 Td (Before) Tj ET", ""),
            ("fill under active clip", "q 0 0 140 24 re W n \(fill) Q \(text)", ""),
            ("clip hides text", "\(fill) q 3 0 8 24 re W n \(text) Q", ""),
            ("matching text colour", "\(fill) 0.5 g BT /Helv 12 Tf 4 7 Td (Before) Tj ET", ""),
            ("alpha fill", "q /Fade gs \(fill) Q \(text)", "/ExtGState << /Fade << /Type /ExtGState /ca 0.5 >> >>"),
            ("pattern fill", "/Pattern cs /Tile scn 0 0 140 24 re f \(text)", "/Pattern << /Tile << /Type /Pattern /PatternType 2 /Shading \(shading) >> >>"),
            ("shading", "/Shade sh \(text)", "/Shading << /Shade \(shading) >>"),
            ("inline image", "BI /W 1 /H 1 /CS /G /BPC 8 ID\nx\nEI \(text)", ""),
            ("fill outside BBox", "0.5 g -1 0 140 24 re f \(text)", "")
        ]
        for testCase in cases {
            let source = T068Fixture.make(.plain, personAppearancePayload: testCase.payload,
                                          personAppearanceExtraResources: testCase.resources)
            _ = try await t072Run(source, [t072Widget(source)], unsupportedCase: testCase.name)
        }
    }

    func testT072AnnotationFlattenLeavesWidgetInteractive() async throws {
        let result = try await t072Run(T068Fixture.make(.plain), [t072Square()])
        let document = try t072Candidate(result)
        let first = try XCTUnwrap(document.page(at: 0))
        XCTAssertFalse(first.annotations.contains { $0.value(forAnnotationKey: .name) as? String == T068Fixture.squareID })
        let person = try XCTUnwrap(first.annotations.first { $0.value(forAnnotationKey: .name) as? String == "T068-person" })
        XCTAssertEqual(person.widgetStringValue, "Before")
        XCTAssertTrue(person.type == "Widget" || person.type == "/Widget")
    }

    func testT072PartialRadioGroupSurvives() async throws {
        let source = t072TextOnlyFixture()
        let phone = try t072Widget(source, field: "contact", object: 15)
        let result = try await t072Run(source, [phone])
        let document = try t072Candidate(result)
        let original = try XCTUnwrap(PDFDocument(data: source)?.page(at: 0)?.annotations.first { $0.value(forAnnotationKey: .name) as? String == "T068-email" })
        let remaining = try XCTUnwrap(document.page(at: 0)?.annotations.filter {
            let name = $0.value(forAnnotationKey: .name) as? String
            return name == "T068-email" || name == "T068-phone"
        })
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(remaining.first?.widgetStringValue, original.widgetStringValue)
        XCTAssertEqual(remaining.first?.value(forAnnotationKey: .name) as? String, "T068-email")
    }

    func testT072UnsafeStoredAppearancesLeaveNoOutput() async throws {
        for kind in [T068Fixture.Kind.missing, .stale, .malformed] {
            let source = t072TextOnlyFixture(kind)
            _ = try await t072Run(source, [t072Widget(source)], unsupportedCase: kind.rawValue)
        }
        for kind in [T068Fixture.Kind.unregistered, .needsAppearances] {
            let source = t072TextOnlyFixture(kind)
            _ = try await t072Run(source, [t072Square()], unsupportedCase: kind.rawValue)
        }
        var broken = String(decoding: t072TextOnlyFixture(), as: UTF8.self)
        let marker = "20 0 obj\n<< /Length "
        let start = try XCTUnwrap(broken.range(of: marker)).upperBound
        let end = try XCTUnwrap(broken[start...].firstIndex(where: { !$0.isNumber }))
        let declaredLength = try XCTUnwrap(Int(broken[start..<end]))
        let brokenLength = String(declaredLength - 1)
        XCTAssertEqual(brokenLength.utf8.count, broken[start..<end].utf8.count, "Keep xref offsets intact")
        broken.replaceSubrange(start..<end, with: brokenLength)
        let source = Data(broken.utf8)
        _ = try await t072Run(source, [t072Square()], unsupportedCase: "broken stream length")
    }

    func testT072MissingMismatchedAndStaleConsent() async throws {
        let source = T068Fixture.make(.plain)
        let selection = try [t072Widget(source), t072Square()]
        for fault in [T072WireFault.missingConsent, .reorderedConsent, .wrongLoss] {
            let result = try await t072Run(source, selection, wireFault: fault)
            XCTAssertEqual(result.error?.code, .fidelityRequiresReview)
        }
        let stale = try await t072Run(source, selection, consentRevision: RevisionID(rawValue: UUID()))
        XCTAssertEqual(stale.error?.code, .revisionConflict)
    }

    func testT072UnknownDuplicateAndWrongTargetRefusals() async throws {
        let source = T068Fixture.make(.plain)
        let unknown = FlattenTarget(pageID: t072Manifest.pageIDs[0], annotationID: UUID())
        let wrongPage = try t072Square(page: 1)
        let duplicate = try [t072Square(), wrongPage]
        let wrongField = try t072Widget(source, field: "office.name")
        for selection in [[unknown], [wrongPage], duplicate, [wrongField]] {
            let result = try await t072Run(source, selection)
            XCTAssertEqual(result.error?.code, .unsupportedContent)
        }
        let result = try await t072Run(source, [t072Square()], wireFault: .duplicateTarget)
        XCTAssertNotNil(result.error)
    }

    func testT072PermissionsAndSignaturePolicy() async throws {
        let restricted = try await t072Run(T068Fixture.make(.restricted), [t072Square()])
        XCTAssertEqual(restricted.error?.code, .permissionDenied)
        let signed = try await t072Run(T068Fixture.make(.signed), [t072Square()])
        XCTAssertEqual(signed.error?.code, .fidelityRequiresReview)
    }

    func testT072CancellationLeavesNoOutput() async throws {
        let result = try await t072Run(T068Fixture.make(.plain), [t072Square()], cancel: true)
        XCTAssertEqual(result.error?.code, .cancelled)
    }

    private enum T072WireFault { case missingConsent, reorderedConsent, wrongLoss, duplicateTarget }

    private struct T072Result {
        let reply: FoundationStageReply?
        let error: OperationError?
        let bytes: Data
    }

    private func t072Candidate(_ result: T072Result) throws -> PDFDocument {
        XCTAssertNil(result.error)
        XCTAssertNotNil(result.reply?.stage)
        XCTAssertFalse(result.bytes.isEmpty)
        return try XCTUnwrap(PDFDocument(data: result.bytes))
    }

    private func t072TextOnlyFixture(_ kind: T068Fixture.Kind = .plain) -> Data {
        let paintedValue = kind == .stale ? "Outdated" : "Before"
        return T068Fixture.make(kind, personAppearancePayload: "0 g BT /Helv 12 Tf 4 7 Td (\(paintedValue)) Tj ET")
    }

    private func t072PageContentHasInk(_ page: CGPDFPage, in rect: CGRect) throws -> Bool {
        let pixels = try t072PageContentRGB(page, in: rect)
        return stride(from: 0, to: pixels.count, by: 3).contains { offset in
            pixels[offset] < 250 && pixels[offset + 1] < 250 && pixels[offset + 2] < 250
        }
    }

    private func t072PageContentRGB(_ page: CGPDFPage, in rect: CGRect) throws -> [UInt8] {
        let scale: CGFloat = 2
        let width = Int(rect.width * scale), height = Int(rect.height * scale)
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                               bytesPerRow: width * 4, space: colorSpace,
                                               bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -rect.minX, y: -rect.minY)
        context.drawPDFPage(page)
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        return stride(from: 0, to: height * context.bytesPerRow, by: 4).flatMap { offset in
            [pixels[offset], pixels[offset + 1], pixels[offset + 2]]
        }
    }

    private func t072Widget(_ bytes: Data, field: String = "person.name", object: Int = 9) throws -> FlattenTarget {
        let seed = "\(t072Revision.rawValue.uuidString):\(t072Hash(bytes)):widget:\(object):0"
        let digest = Array(SHA256.hash(data: Data(seed.utf8)))
        let identity = UUID(uuid: (digest[0], digest[1], digest[2], digest[3], digest[4], digest[5], digest[6], digest[7],
                                   digest[8], digest[9], digest[10], digest[11], digest[12], digest[13], digest[14], digest[15]))
        return try FlattenTarget(pageID: t072Manifest.pageIDs[0], field: field, widgetID: identity)
    }

    private func t072Square(page: Int = 0) throws -> FlattenTarget {
        FlattenTarget(pageID: t072Manifest.pageIDs[page], annotationID: try XCTUnwrap(UUID(uuidString: T068Fixture.squareID)))
    }

    private func t072Run(_ bytes: Data, _ targets: [FlattenTarget], consentRevision: RevisionID? = nil,
                         wireFault: T072WireFault? = nil, cancel: Bool = false,
                         unsupportedCase: String? = nil) async throws -> T072Result {
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("t072-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let sourceURL = directory.appendingPathComponent("source.pdf")
        let stageURL = directory.appendingPathComponent("stage.pdf")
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
        let session = SessionID(rawValue: UUID())
        let revision = RevisionBinding(revisionID: t072Revision, contentHash: t072Hash(bytes))
        let consent = try FlattenConsent(selection: targets, revisionID: consentRevision ?? t072Revision, acknowledgedLoss: .editability)
        let command = try FlattenSelectionCommand(selection: targets, consent: consent)
        let operation = OperationRequest(operationID: UUID(), sessionID: session, expectedRevisionID: t072Revision,
                                         command: .flatten(command), idempotencyKey: UUID())
        let descriptor = WorkerSourceDescriptor(operationID: operation.operationID, sessionID: session, revision: revision,
            identity: SourceIdentity(resourceIdentifier: try t072Identity(sourceFD), contentHash: revision.contentHash),
            byteCount: Int64(bytes.count))
        let transport = WorkerTransportRequest(schemaVersion: 1, operation: operation, sources: [descriptor],
            stage: .init(stageID: UUID(), resourceIdentifier: try t072Identity(stageFD), byteLimit: WorkerTransportCodec.maximumStageBytes))
        let request = FoundationStageRequest(transport: transport, manifest: t072Manifest, phase: .selectiveFlatten)
        let client = DocumentWorkerClient()
        var reply: FoundationStageReply?, error: OperationError?
        do {
            let admitted = try wireFault.map { try t072Decode(request, fault: $0) } ?? request
            if cancel {
                let job = Task { @MainActor in
                    withUnsafeCurrentTask { $0?.cancel() }
                    return try await client.execute(admitted, credential: nil, sources: [source], stages: [stage])
                }
                reply = try await job.value
            } else {
                reply = try await client.execute(admitted, credential: nil, sources: [source], stages: [stage])
            }
            error = reply?.error
        } catch let failure as OperationError { error = failure }
        let candidate = try Data(contentsOf: stageURL)
        let label = unsupportedCase ?? "selective flatten"
        XCTAssertEqual(try Data(contentsOf: sourceURL), bytes, "\(label): source bytes changed")
        XCTAssertTrue(client.foundationDrained)
        if unsupportedCase != nil {
            XCTAssertEqual(error?.code, .unsupportedContent, label)
        }
        if unsupportedCase != nil || error != nil || wireFault != nil || cancel {
            XCTAssertTrue(candidate.isEmpty, "\(label): stage contains bytes")
            XCTAssertNil(reply?.stage, "\(label): unexpected stage descriptor")
        }
        return T072Result(reply: reply, error: error, bytes: candidate)
    }

    private func t072Decode(_ request: FoundationStageRequest, fault: T072WireFault) throws -> FoundationStageRequest {
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        var transport = try XCTUnwrap(root["transport"] as? [String: Any])
        var operation = try XCTUnwrap(transport["operation"] as? [String: Any])
        var command = try XCTUnwrap(operation["command"] as? [String: Any])
        var flatten = try XCTUnwrap(command["flatten"] as? [String: Any])
        var consent = try XCTUnwrap(flatten["consent"] as? [String: Any])
        switch fault {
        case .missingConsent:
            flatten.removeValue(forKey: "consent")
        case .reorderedConsent:
            consent["selection"] = Array(try XCTUnwrap(consent["selection"] as? [[String: Any]]).reversed())
            flatten["consent"] = consent
        case .wrongLoss:
            consent["acknowledgedLoss"] = "appearance"
            flatten["consent"] = consent
        case .duplicateTarget:
            let selection = try XCTUnwrap(flatten["selection"] as? [[String: Any]])
            flatten["selection"] = selection + selection
            consent["selection"] = selection + selection
            flatten["consent"] = consent
        }
        command["flatten"] = flatten
        operation["command"] = command
        transport["operation"] = operation
        root["transport"] = transport
        return try WorkerTransportCodec.decode(FoundationStageRequest.self, JSONSerialization.data(withJSONObject: root))
    }

    private func t072Hash(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private func t072Identity(_ descriptor: Int32) throws -> Data {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw OperationError(code: .verificationFailed) }
        return Data([UInt64(UInt32(bitPattern: info.st_dev)), UInt64(info.st_ino)].flatMap { value in
            (0..<8).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
        })
    }
}
