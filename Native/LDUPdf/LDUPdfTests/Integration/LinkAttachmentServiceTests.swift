import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import XCTest
@testable import LDUPdf

/// Authored BEFORE the producer. Parent wiring is specified in HANDOFF.md.
/// All positive bytes come from the signed worker's existing execute selector.
/// These tests intentionally keep required Fit/add-attachment positives visible
/// when the public platform API cannot satisfy them. No skip/refusal is success.
@MainActor final class LinkAttachmentServiceTests: XCTestCase {
    func testTypedAndSDKLinksPreserveBothExistingAndAbsentTrailerIDs() async throws {
        for id in [nil, "[<0011223344556677> <8899AABBCCDDEEFF>]"] as [String?] {
            for fit in [false, true] {
                let f = try await files(T035Fixture.pdf(trailerID: id))
                let target: LinkTargetValue = fit ? .internal(anchor: ReaderAnchor(fitPageID: f.manifest.pageIDs[1])) : .web(url: "https://example.org/id")
                let output = try await run(f, .addLink(pageID: f.manifest.pageIDs[0], bounds: Self.quad(70, 160), target: target))
                let before = try T035PDFSyntax(f.original), after = try T035PDFSyntax(output)
                XCTAssertEqual(before.trailer[Data("ID".utf8)], after.trailer[Data("ID".utf8)])
                if !fit {
                    let damaged = try T035Fixture.replacing(output, "https://example.org/id", "https://example.org/xx")
                    let operation = OperationRequest(operationID: UUID(), sessionID: f.session, expectedRevisionID: f.revision,
                        command: .content(command: .addLink(pageID: f.manifest.pageIDs[0], bounds: Self.quad(70, 160), target: target)), idempotencyKey: UUID())
                    XCTAssertThrowsError(try T035StageVerifier.verify(source: f.original, candidate: damaged, operation: operation, manifest: f.manifest))
                }
            }
        }
    }

    func testSDKWebAddChangeRemoveCorrelateIDsAndPreserveOriginalPresenceExactly() async throws {
        for id in [nil, "[<0011223344556677> <8899AABBCCDDEEFF>]"] as [String?] {
            let f = try await files(T035Fixture.pdf(trailerID: id))
            let originalID = try T035PDFSyntax(f.original).trailer[Data("ID".utf8)]
            let added = try await run(f, .addLink(pageID: f.manifest.pageIDs[0], bounds: Self.quad(70, 160), target: .web(url: "https://example.org/id-positive")))
            let next = try await files(added, manifest: f.manifest)
            let selected = try await hit(next, at: .init(x: 80, y: 170), kind: .link)
            let changed = try await run(next, .changeLink(token: selected.token, target: .web(url: "https://example.org/id-changed")))
            let last = try await files(changed, manifest: f.manifest)
            let target = try await hit(last, at: .init(x: 80, y: 170), kind: .link)
            let removed = try await run(last, .removeElement(token: target.token))
            for output in [added, changed, removed] {
                XCTAssertEqual(try T035PDFSyntax(output).trailer[Data("ID".utf8)], originalID)
            }
            XCTAssertEqual(try T035Readback.read(removed), try T035Readback.read(f.original))
        }
    }

    func testSDKWebRawIDTamperingRefusesAfterGenuineSerialization() async throws {
        for id in [nil, "[<0011223344556677> <8899AABBCCDDEEFF>]"] as [String?] {
            for change in ["add", "change", "remove"] {
                let f = try await files(T035Fixture.pdf(trailerID: id))
                let selected = try await hit(f, at: .init(x: 60, y: 110), kind: .link)
                let command: EditingCommand
                switch change {
                case "add": command = .addLink(pageID: f.manifest.pageIDs[0], bounds: Self.quad(70, 160), target: .web(url: "https://example.org/raw-id"))
                case "change": command = .changeLink(token: selected.token, target: .web(url: "https://example.org/raw-id"))
                default: command = .removeElement(token: selected.token)
                }
                // Same valid request first traverses the real signed producer.
                let positive = try await run(f, command)
                XCTAssertEqual(try T035PDFSyntax(positive).trailer[Data("ID".utf8)], try T035PDFSyntax(f.original).trailer[Data("ID".utf8)])
                for fault in ["t035RawIDFirstLoss", "t035RawIDRemoval", "t035RawIDUnrelatedPair", "t035RawIDEqualForgery"] {
                    let reply = try await call(f, command, qualification: fault)
                    XCTAssertEqual(reply.error?.code, .fidelityRequiresReview); XCTAssertNil(reply.stage)
                    XCTAssertTrue(f.drained); XCTAssertTrue(try f.readStage().isEmpty)
                    XCTAssertEqual(try Data(contentsOf: f.sourceURL), f.original)
                }
            }
        }
    }

    func testFinalVerifierRejectsReencodedUntouchedStreamAfterActualSuccessfulLinkEdit() async throws {
        let f = try await files(T035Fixture.pdf(trailerID: "[<0011223344556677> <8899AABBCCDDEEFF>]"))
        let command = EditingCommand.addLink(pageID: f.manifest.pageIDs[0], bounds: Self.quad(70, 160), target: .web(url: "https://example.org/recompress"))
        let output = try await run(f, command)
        try T035StageVerifier.verify(source: f.original, candidate: output, operation: f.operation(command), manifest: f.manifest)
        let changed = try T035Fixture.recompressUntouchedStream(output)
        XCTAssertNotEqual(changed, output)
        XCTAssertEqual(try T035Readback.read(changed), try T035Readback.read(output))
        XCTAssertEqual(try T033Fixtures.raster(changed, page: 2), try T033Fixtures.raster(output, page: 2))
        XCTAssertEqual(try T035PDFSyntax(changed).trailer, try T035PDFSyntax(output).trailer)
        XCTAssertThrowsError(try T035StageVerifier.verify(source: f.original, candidate: changed,
            operation: f.operation(command), manifest: f.manifest)) {
            XCTAssertEqual(($0 as? OperationError)?.code, .fidelityRequiresReview)
        }
    }

    func testTypedAttachmentAddHitAndRemoveRetainsOriginalGraph() async throws {
        let f = try await files(T035Fixture.pdf())
        let descriptor = try AttachmentDescriptor(resourceID: UUID(), fileName: "Résumé 日本語.bin", declaredBytes: Int64(T035Fixture.payload.count))
        let resource = try SelectedAttachmentResource(descriptor: descriptor, bytes: T035Fixture.payload)
        let added = try await run(f, .addAttachment(pageID: f.manifest.pageIDs[0], fileName: descriptor.fileName, resourceID: descriptor.resourceID), resources: [resource])
        XCTAssertEqual(try T035Readback.read(added).attachments, [T035Fixture.payload])
        var damaged = added, wrongPayload = T035Fixture.payload
        wrongPayload[wrongPayload.count-1] ^= 1
        damaged.replaceSubrange(try XCTUnwrap(damaged.range(of: T035Fixture.payload)), with: wrongPayload)
        let operation = OperationRequest(operationID: UUID(), sessionID: f.session, expectedRevisionID: f.revision,
            command: .content(command: .addAttachment(pageID: f.manifest.pageIDs[0], fileName: descriptor.fileName, resourceID: descriptor.resourceID)), idempotencyKey: UUID())
        XCTAssertThrowsError(try T035StageVerifier.verify(source: f.original, candidate: damaged, operation: operation, manifest: f.manifest, resources: [resource]))
        let next = try await files(added, manifest: f.manifest)
        let selection = try await hit(next, at: PDFPoint(x: 30, y: 310), kind: .attachment)
        let removed = try await run(next, .removeElement(token: selection.token))
        XCTAssertEqual(try T035Readback.read(removed), try T035Readback.read(f.original))
        XCTAssertNil(try T035PDFSyntax(removed).trailer[Data("ID".utf8)])
    }
    func testSignedWebAddChangeRemovePreservesUnselectedGraphsAndSource() async throws {
        let f = try await files(T035Fixture.pdf())
        let before = try T035Readback.read(f.original)
        let added = try await run(f, .addLink(pageID: f.manifest.pageIDs[0], bounds: Self.quad(70, 160),
            target: .web(url: "http://example.org/selected?q=1#two")))
        let read = try T035Readback.read(added)
        XCTAssertEqual(read.links.map(\.uri), ["https://example.com/old", "http://example.org/selected?q=1#two"])
        XCTAssertEqual(read.canaries, before.canaries); XCTAssertEqual(read.notes, before.notes)
        let next = try await files(added, manifest: f.manifest)
        let selection = try await hit(next, at: PDFPoint(x: 80, y: 170), kind: .link)
        let changed = try await run(next, .changeLink(token: selection.token, target: .web(url: "https://example.org/new")))
        XCTAssertEqual(try T035Readback.read(changed).links.map(\.uri), ["https://example.com/old", "https://example.org/new"])
        let last = try await files(changed, manifest: f.manifest)
        let current = try await hit(last, at: PDFPoint(x: 80, y: 170), kind: .link)
        let removed = try await run(last, .removeElement(token: current.token))
        XCTAssertEqual(try T035Readback.read(removed), before)
    }

    func testSignedXYZLinkBindsActualDestinationPageAndCoordinates() async throws {
        let f = try await files(T035Fixture.pdf())
        let output = try await run(f, .addLink(pageID: f.manifest.pageIDs[0], bounds: Self.quad(70, 160),
            target: .internal(anchor: ReaderAnchor(pageID: f.manifest.pageIDs[1], point: PDFPoint(x: 25, y: 350)))))
        let link = try XCTUnwrap(T035Readback.read(output).links.last)
        XCTAssertEqual(link.mode, "XYZ"); XCTAssertEqual(link.destinationPage, 1)
        XCTAssertEqual(link.x, 25); XCTAssertEqual(link.y, 350); XCTAssertTrue(link.unspecifiedZoom)
        let current = try await files(output, manifest: f.manifest)
        let selected = try await hit(current, at: PDFPoint(x: 80, y: 170), kind: .link)
        let changed = try await run(current, .changeLink(token: selected.token,
            target: .internal(anchor: ReaderAnchor(pageID: current.manifest.pageIDs[0], point: PDFPoint(x: 30, y: 250)))))
        let actual = try XCTUnwrap(T035Readback.read(changed).links.last)
        XCTAssertEqual(actual.mode, "XYZ"); XCTAssertEqual(actual.destinationPage, 0)
        XCTAssertEqual(actual.x, 30); XCTAssertEqual(actual.y, 250); XCTAssertTrue(actual.unspecifiedZoom)
        let final = try await files(changed, manifest: f.manifest)
        let chosen = try await hit(final, at: PDFPoint(x: 80, y: 170), kind: .link)
        let removed = try await run(final, .removeElement(token: chosen.token))
        XCTAssertEqual(try T035Readback.read(removed).links.map(\.uri), ["https://example.com/old"])
    }

    func testRequiredFitAddRemainsAnExplicitQualificationGate() async throws {
        let f = try await files(T035Fixture.pdf())
        let output = try await run(f, .addLink(pageID: f.manifest.pageIDs[0], bounds: Self.quad(70, 160),
            target: .internal(anchor: ReaderAnchor(fitPageID: f.manifest.pageIDs[1]))))
        let link = try XCTUnwrap(T035Readback.read(output).links.last)
        XCTAssertEqual(link.mode, "Fit"); XCTAssertEqual(link.destinationPage, 1)
        XCTAssertNil(link.x); XCTAssertNil(link.y)
    }

    func testTypedXYZActualPositiveRejectsWrongPagePointZoomAndModeAndPreservesIDs() async throws {
        for id in [nil, "[<0011223344556677> <8899AABBCCDDEEFF>]"] as [String?] {
            let f = try await files(T035Fixture.pdf(trailerID: id))
            let command = EditingCommand.addLink(pageID: f.manifest.pageIDs[0], bounds: Self.quad(70, 160),
                target: .internal(anchor: ReaderAnchor(pageID: f.manifest.pageIDs[1], point: .init(x: 25, y: 350))))
            let output = try await run(f, command), syntax = try T035PDFSyntax(output)
            let pages = try syntax.pageReferences(), annotations = try syntax.annotations(page: pages[0])
            let link = try syntax.dictionary(try XCTUnwrap(annotations.last))
            let destination = try syntax.array(try XCTUnwrap(link[Data("Dest".utf8)]))
            XCTAssertEqual(destination, [.reference(pages[1]), .name(Data("XYZ".utf8)), .number("25"), .number("350"), .null])
            XCTAssertEqual(try T035PDFSyntax(f.original).trailer[Data("ID".utf8)], syntax.trailer[Data("ID".utf8)])
            let actual = try XCTUnwrap(T035Readback.read(output).links.last)
            XCTAssertEqual(actual.destinationPage, 1); XCTAssertEqual(actual.x, 25); XCTAssertEqual(actual.y, 350); XCTAssertTrue(actual.unspecifiedZoom)
            let attachment = XCTAttachment(data: output, uniformTypeIdentifier: "com.adobe.pdf")
            attachment.name = "T035-typed-XYZ-positive"; attachment.lifetime = .keepAlways; add(attachment)
            // Equal-length changes in the ACTUAL typed output keep xref offsets
            // valid and isolate semantics. No fixture replaces the positive.
            let suffix = "/XYZ 25 350 null"
            let reference = "\(pages[1].object) \(pages[1].generation) R " + suffix
            let wrongPage = "\(pages[0].object) \(pages[0].generation) R " + suffix
            for (old, new) in [(reference, wrongPage), (suffix, "/XYZ 26 350 null"),
                               (suffix, "/XYZ 25 350 1   "), (suffix, "/Fit 25 350 null")] {
                let damaged = try T035Fixture.replacing(output, old, new)
                XCTAssertNotEqual(damaged, output)
                XCTAssertThrowsError(try T035StageVerifier.verify(source: f.original, candidate: damaged,
                    operation: f.operation(command), manifest: f.manifest)) {
                    XCTAssertEqual(($0 as? OperationError)?.code, .fidelityRequiresReview)
                }
            }
        }
    }

    func testChangeAndRemoveImportedFitNeverCoercesItToXYZ() async throws {
        let original = T035Fixture.pdf(link: "/Dest [4 0 R /Fit]")
        let f = try await files(original)
        let selected = try await hit(f, at: PDFPoint(x: 60, y: 110), kind: .link)
        guard case .link(let descriptor) = selected.payload else { return XCTFail("Expected actual link descriptor") }
        XCTAssertEqual(descriptor.target, .internal(anchor: ReaderAnchor(fitPageID: f.manifest.pageIDs[1])))
        let changed = try await run(f, .changeLink(token: selected.token, target: .web(url: "https://example.org/changed")))
        XCTAssertEqual(try T035Readback.read(changed).links.first?.uri, "https://example.org/changed")
        let removed = try await run(f, .removeElement(token: selected.token))
        XCTAssertTrue(try T035Readback.read(removed).links.isEmpty)
    }

    func testRequiredFitRetargetRemainsAnExplicitQualificationGate() async throws {
        let f = try await files(T035Fixture.pdf(link: "/Dest [4 0 R /Fit]"))
        let selected = try await hit(f, at: PDFPoint(x: 60, y: 110), kind: .link)
        let changed = try await run(f, .changeLink(token: selected.token,
            target: .internal(anchor: ReaderAnchor(fitPageID: f.manifest.pageIDs[0]))))
        let actual = try XCTUnwrap(T035Readback.read(changed).links.first)
        XCTAssertEqual(actual.mode, "Fit"); XCTAssertEqual(actual.destinationPage, 0)
        XCTAssertNil(actual.x); XCTAssertNil(actual.y)
    }

    func testSelectedAttachmentInspectionAndRemovalObserveActualEmbeddedBytes() async throws {
        let name = "Résumé 日本語.bin"
        let f = try await files(T035Fixture.pdf(attachment: true, attachmentFileName: name))
        let before = try T035Readback.read(f.original)
        XCTAssertEqual(before.attachments, [T035Fixture.payload])
        let selected = try await hit(f, at: PDFPoint(x: 30, y: 310), kind: .attachment)
        guard case .attachment(let descriptor) = selected.payload else { return XCTFail("Expected attachment") }
        XCTAssertEqual(descriptor.declaredBytes, Int64(T035Fixture.payload.count))
        XCTAssertEqual(descriptor.fileName, name); XCTAssertEqual(before.fileNames, [name])
        let removed = try await run(f, .removeElement(token: selected.token))
        let after = try T035Readback.read(removed)
        XCTAssertTrue(after.attachments.isEmpty); XCTAssertEqual(after.links, before.links)
        XCTAssertEqual(after.notes, before.notes); XCTAssertEqual(after.canaries, before.canaries)
    }

    func testSelectedAttachmentRemovalPreservesAbsentAndPresentInfoIDsAndSharedPayloads() async throws {
        for info in [false, true] {
            for ids in [nil, "[<0011223344556677> <8899AABBCCDDEEFF>]"] as [String?] {
                for selectedPage in [0, 1] {
                    let f = try await files(Self.attachmentRemovalFixture(info: info, ids: ids, selectedPage: selectedPage))
                    let reply = try await call(f, .hitTest(pageID: f.manifest.pageIDs[selectedPage], point: .init(x: 30, y: 310)), inspect: true)
                    XCTAssertNil(reply.error)
                    let selected = try XCTUnwrap(reply.contentElements?.first { $0.kind == .attachment })
                    let command = EditingCommand.removeElement(token: selected.token)
                    let output = try await run(f, command)
                    XCTAssertTrue(f.drained)
                    try T035StageVerifier.verify(source: f.original, candidate: output, operation: f.operation(command), manifest: f.manifest)
                    let before = try T035PDFSyntax(f.original), after = try T035PDFSyntax(output)
                    XCTAssertEqual(before.trailer[Data("ID".utf8)], after.trailer[Data("ID".utf8)])
                    if info {
                        XCTAssertEqual(try before.dictionary(XCTUnwrap(before.trailer[Data("Info".utf8)])),
                            try after.dictionary(XCTUnwrap(after.trailer[Data("Info".utf8)])))
                    } else { XCTAssertNil(after.trailer[Data("Info".utf8)]) }
                    let original = try T035Readback.read(f.original), saved = try T035Readback.read(output)
                    XCTAssertEqual(original.attachments, [T035Fixture.payload, T035Fixture.payload])
                    XCTAssertEqual(saved.attachments, [T035Fixture.payload]); XCTAssertEqual(saved.fileNames, ["sample.bin"])
                    XCTAssertEqual(saved.links, original.links); XCTAssertEqual(saved.notes, original.notes)
                    XCTAssertEqual(saved.canaries, original.canaries)
                    let catalog = try after.dictionary(after.root), pages = try after.pageReferences()
                    let retainedPage = try after.annotations(page: pages[1 - selectedPage])
                    let retained = try after.dictionary(XCTUnwrap(retainedPage.last))
                    XCTAssertEqual(retained[Data("FS".utf8)], catalog[Data("T044FS".utf8)])
                    let fs = try after.dictionary(XCTUnwrap(retained[Data("FS".utf8)]))
                    let ef = try after.dictionary(XCTUnwrap(fs[Data("EF".utf8)]))
                    XCTAssertEqual(ef[Data("F".utf8)], ef[Data("UF".utf8)])
                    XCTAssertEqual(ef[Data("F".utf8)], catalog[Data("T044EF".utf8)])
                }
            }
        }
    }

    func testSelectedAttachmentRemovalRefusesDuplicateAndSurvivingIncomingReferences() async throws {
        for fixture in [
            try Self.attachmentRemovalFixture(duplicate: true),
            try Self.attachmentRemovalFixture(catalogExtra: "/T044Incoming << /Nested [9 0 R] >>"),
            try Self.attachmentRemovalFixture(retainedExtra: "/IRT 9 0 R")
        ] {
            let f = try await files(fixture)
            let selected = try await hit(f, at: .init(x: 30, y: 310), kind: .attachment)
            try await refuse(f, .removeElement(token: selected.token), .unsupportedContent)
            XCTAssertTrue(f.drained)
        }
    }

    func testSelectedAttachmentRemovalKeepsCurrentTokenSourceAndLockAdmission() async throws {
        let f = try await files(Self.attachmentRemovalFixture())
        let token = try await hit(f, at: .init(x: 30, y: 310), kind: .attachment).token
        let forged = SelectionToken(sessionID: token.sessionID, revisionID: token.revisionID, pageID: token.pageID,
            engineObjectLocator: "t035:annotation:0:0", boundingQuads: token.boundingQuads, contentFingerprint: token.contentFingerprint)
        let stale = SelectionToken(sessionID: token.sessionID, revisionID: RevisionID(rawValue: UUID()), pageID: token.pageID,
            engineObjectLocator: token.engineObjectLocator, boundingQuads: token.boundingQuads, contentFingerprint: token.contentFingerprint)
        let wrongPage = SelectionToken(sessionID: token.sessionID, revisionID: token.revisionID, pageID: f.manifest.pageIDs[1],
            engineObjectLocator: token.engineObjectLocator, boundingQuads: token.boundingQuads, contentFingerprint: token.contentFingerprint)
        for invalid in [forged, stale, wrongPage] { try await refuse(f, .removeElement(token: invalid), .revisionConflict) }
        try await refuse(f, .removeElement(token: token), .sourceChanged, wrongHash: true)
        let cancelled = await Task { @MainActor () -> OperationErrorCode? in
            withUnsafeCurrentTask { $0?.cancel() }
            do { _ = try await self.run(f, .removeElement(token: token)); return nil }
            catch { return (error as? OperationError)?.code }
        }.value
        XCTAssertEqual(cancelled, .cancelled); XCTAssertTrue(f.drained)
        XCTAssertTrue(try f.readStage().isEmpty); XCTAssertEqual(try Data(contentsOf: f.sourceURL), f.original)
        for flag in [64, 128, 512] {
            let locked = try await files(Self.attachmentRemovalFixture(selectedExtra: "/F \(flag)"))
            let selected = try await hit(locked, at: .init(x: 30, y: 310), kind: .attachment)
            XCTAssertFalse(selected.editability.editable)
            try await refuse(locked, .removeElement(token: selected.token), .unsupportedContent)
        }
    }

    func testSelectedAttachmentRemovalFinalProofRejectsWrongOccurrenceInfoIDsAndStreamLoss() async throws {
        let f = try await files(Self.attachmentRemovalFixture(ids: "[<0011223344556677> <8899AABBCCDDEEFF>]"))
        let selected = try await hit(f, at: .init(x: 30, y: 310), kind: .attachment)
        let command = EditingCommand.removeElement(token: selected.token)
        let output = try await run(f, command)
        try T035StageVerifier.verify(source: f.original, candidate: output, operation: f.operation(command), manifest: f.manifest)
        let otherReply = try await call(f, .hitTest(pageID: f.manifest.pageIDs[1], point: .init(x: 90, y: 310)), inspect: true)
        let other = try XCTUnwrap(otherReply.contentElements?.first { $0.kind == .attachment })
        let wrongOccurrence = try await run(f, .removeElement(token: other.token))
        for damaged in [wrongOccurrence,
            try T035Fixture.replacing(output, "info-retained", "info-damaged!"),
            try T035Fixture.replacing(output, "/Info", "/Gone"),
            try T035Fixture.replacing(output, "/ID", "/ZZ"),
            try T035Fixture.recompressUntouchedStream(output)] {
            XCTAssertThrowsError(try T035StageVerifier.verify(source: f.original, candidate: damaged,
                operation: f.operation(command), manifest: f.manifest)) {
                XCTAssertEqual(($0 as? OperationError)?.code, .fidelityRequiresReview)
            }
        }
    }

    // T044 post-attachment-independent-review.md High, authored UNRUN.
    // Scope sanity: selected Remove only; existing source/stage/new-copy harness.
    // Run this required-success baseline separately from each canary selector.
    func testT044AttachmentRemovalLiveXrefPositiveBaseline() async throws {
        let f = try await files(T035Fixture.pdf(attachment: true))
        let selected = try await hit(f, at: .init(x: 30, y: 310), kind: .attachment)
        let command = EditingCommand.removeElement(token: selected.token)
        let output = try await run(f, command)
        try t044RequireSelectedAttachmentRemoved(f, output: output, command: command)
    }

    func testT044AttachmentRemovalPreservesUnreachableLiveDictionaryOrRefuses() async throws {
        let expected = T035PDFValue.dictionary([Data("T044Canary".utf8): .string(Data("unreachable-live-dictionary".utf8))])
        let bytes = try Self.t044AttachmentLiveFixture(Data("<< /T044Canary (unreachable-live-dictionary) >>".utf8))
        try Self.t044ProveLiveOutsideTrailerReach(bytes, expected: expected)
        let f = try await files(bytes)
        let selected = try await hit(f, at: .init(x: 30, y: 310), kind: .attachment)
        guard let output = try await t044AttachmentRemovalOrHonestRefusal(f, token: selected.token) else { return }
        // Intended RED: a successful Remove must retain this actual live object,
        // even though no catalog/trailer walk can see it. Renumbering is allowed.
        XCTAssertEqual(try Self.t044LiveValues(output).filter { $0 == expected }.count, 1,
            "High: successful selected attachment removal silently lost an unrelated live dictionary")
    }

    func testT044AttachmentRemovalPreservesUnreachableLiveStreamOrRefuses() async throws {
        let payload = Data([0, 255, 37, 10, 13]) + Data("T044-unreachable-live-stream".utf8)
        let dictionary: [Data: T035PDFValue] = [Data("Length".utf8): .number(String(payload.count)),
            Data("T044Canary".utf8): .string(Data("unreachable-live-stream".utf8))]
        let expected = T035PDFValue.stream(dictionary, payload)
        var body = Data("<< /Length \(payload.count) /T044Canary (unreachable-live-stream) >>\nstream\n".utf8)
        body.append(payload); body.append(Data("\nendstream".utf8))
        let bytes = try Self.t044AttachmentLiveFixture(body)
        try Self.t044ProveLiveOutsideTrailerReach(bytes, expected: expected)
        let f = try await files(bytes)
        let selected = try await hit(f, at: .init(x: 30, y: 310), kind: .attachment)
        guard let output = try await t044AttachmentRemovalOrHonestRefusal(f, token: selected.token) else { return }
        // Exact dictionary and encoded payload; this unfiltered stream's decoded
        // payload is independently checked too. A byte substring is insufficient.
        let saved = try T035PDFSyntax(output)
        let matches = try Self.t044LiveValues(output).filter { $0 == expected }
        XCTAssertEqual(matches.count, 1,
            "High: successful selected attachment removal silently lost an unrelated live stream")
        if case .stream(let fields, let raw)? = matches.first {
            XCTAssertEqual(try saved.decodedStream(raw, dictionary: fields), payload)
        }
    }

    func testT044AttachmentRemovalRefusesUnreachableLiveIncomingReference() async throws {
        let expected = T035PDFValue.dictionary([Data("T044Canary".utf8): .string(Data("live-incoming-reference".utf8)),
            Data("Selected".utf8): .reference(T035PDFReference(object: 9, generation: 0))])
        let bytes = try Self.t044AttachmentLiveFixture(Data("<< /T044Canary (live-incoming-reference) /Selected 9 0 R >>".utf8))
        try Self.t044ProveLiveOutsideTrailerReach(bytes, expected: expected)
        let source = try T035PDFSyntax(bytes)
        XCTAssertEqual(try source.dictionary(.reference(.init(object: 9, generation: 0)))[Data("Subtype".utf8)],
            .name(Data("FileAttachment".utf8)), "The live inbound edge targets the actual selected annotation")
        let f = try await files(bytes)
        let selected = try await hit(f, at: .init(x: 30, y: 310), kind: .attachment)
        let output = try await t044AttachmentRemovalOrHonestRefusal(f, token: selected.token)
        // Intended RED: retaining a dangling edge OR silently dropping its live
        // owner is forbidden. Unlike unrelated canaries, preservation is no exit.
        XCTAssertNil(output, "High: a live unreachable object refers to the selected annotation; Remove must refuse with no stage")
    }

    /// The existing literal writer emits a real contiguous classic live xref.
    /// Object 12 is physical and live, with no new edge from any original body.
    private static func t044AttachmentLiveFixture(_ canary: Data) throws -> Data {
        let source = T035Fixture.pdf(attachment: true)
        var objects = try (1...11).map { number -> Data in
            let header = try XCTUnwrap(source.range(of: Data("\(number) 0 obj\n".utf8)))
            let end = try XCTUnwrap(source.range(of: Data("\nendobj\n".utf8), in: header.upperBound..<source.endIndex))
            return source.subdata(in: header.upperBound..<end.lowerBound)
        }
        objects.append(canary)
        return T035Fixture.write(objects)
    }

    private static func t044ProveLiveOutsideTrailerReach(_ bytes: Data, expected: T035PDFValue) throws {
        // This strict reader admits EVERY xref slot before returning. object()
        // can only resolve through a live xref offset, never through a byte scan.
        let syntax = try T035PDFSyntax(bytes), canary = T035PDFReference(object: 12, generation: 0)
        XCTAssertEqual(syntax.trailer[Data("Size".utf8)], .number("13"))
        XCTAssertEqual(try syntax.object(canary), expected, "SETUP: canary must occupy a live xref slot before the operation")
        var reachable = Set<T035PDFReference>()
        func visit(_ value: T035PDFValue) throws {
            switch value {
            case .reference(let ref):
                if reachable.insert(ref).inserted { try visit(syntax.object(ref)) }
            case .array(let values): for value in values { try visit(value) }
            case .dictionary(let fields), .stream(let fields, _): for value in fields.values { try visit(value) }
            default: break
            }
        }
        try visit(.dictionary(syntax.trailer))
        XCTAssertTrue(reachable.contains(.init(object: 9, generation: 0)), "SETUP: selected annotation is trailer-reachable")
        XCTAssertFalse(reachable.contains(canary), "SETUP: canary must be outside the entire trailer-reachable graph")
        guard syntax.trailer[Data("Size".utf8)] == .number("13"), try syntax.object(canary) == expected,
              reachable.contains(.init(object: 9, generation: 0)), !reachable.contains(canary) else {
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    private static func t044LiveValues(_ bytes: Data) throws -> [T035PDFValue] {
        let syntax = try T035PDFSyntax(bytes)
        let size = try XCTUnwrap(syntax.trailer[Data("Size".utf8)].flatMap { syntax.integer($0) })
        return try (1..<size).map { try syntax.object(.init(object: $0, generation: 0)) }
    }

    private func t044RequireSelectedAttachmentRemoved(_ f: T035Files, output: Data, command: EditingCommand) throws {
        try T035StageVerifier.verify(source: f.original, candidate: output, operation: f.operation(command), manifest: f.manifest)
        let before = try T035Readback.read(f.original), after = try T035Readback.read(output)
        XCTAssertEqual(before.attachments, [T035Fixture.payload]); XCTAssertTrue(after.attachments.isEmpty)
        XCTAssertEqual(after.links, before.links); XCTAssertEqual(after.notes, before.notes); XCTAssertEqual(after.canaries, before.canaries)
        XCTAssertTrue(f.drained); XCTAssertEqual(try Data(contentsOf: f.sourceURL), f.original)
    }

    private func t044AttachmentRemovalOrHonestRefusal(_ f: T035Files, token: SelectionToken) async throws -> Data? {
        func refused(_ code: OperationErrorCode) throws {
            XCTAssertTrue([OperationErrorCode.unsupportedContent, .fidelityRequiresReview].contains(code),
                "An admitted live-object fixture needs an explicit unsupported/fidelity refusal")
            XCTAssertTrue(f.drained); XCTAssertTrue(try f.readStage().isEmpty)
            XCTAssertEqual(try Data(contentsOf: f.sourceURL), f.original)
        }
        let command = EditingCommand.removeElement(token: token)
        let reply: FoundationStageReply
        do { reply = try await call(f, command) }
        catch let error as OperationError { try refused(error.code); return nil }
        if let error = reply.error {
            XCTAssertNil(reply.stage); try refused(error.code); return nil
        }
        let receipt = try XCTUnwrap(reply.stage, "Neither refusal nor a verified stage is an honest outcome")
        let output = try f.readStage()
        XCTAssertFalse(output.isEmpty); XCTAssertNotEqual(output, f.original)
        XCTAssertEqual(receipt.byteCount, Int64(output.count)); XCTAssertEqual(receipt.contentHash, T035Files.hash(output))
        try t044RequireSelectedAttachmentRemoved(f, output: output, command: command)
        return output
    }

    func testRequiredAttachmentAddUnicodeAndExactPayloadRemainsQualificationGate() async throws {
        let f = try await files(T035Fixture.pdf())
        let descriptor = try AttachmentDescriptor(resourceID: UUID(), fileName: "Résumé 日本語.bin", declaredBytes: Int64(T035Fixture.payload.count))
        let resource = try SelectedAttachmentResource(descriptor: descriptor, bytes: T035Fixture.payload)
        let output = try await run(f, .addAttachment(pageID: f.manifest.pageIDs[0], fileName: descriptor.fileName,
            resourceID: descriptor.resourceID), resources: [resource])
        let after = try T035Readback.read(output)
        XCTAssertEqual(after.attachments, [T035Fixture.payload]); XCTAssertEqual(after.fileNames, [descriptor.fileName])
    }

    func testUnsafeURIsMissingTargetsAndUnselectedResourcesRefuseWithoutStage() async throws {
        let f = try await files(T035Fixture.pdf())
        for uri in ["javascript:alert(1)", "file:///etc/passwd", "https://user:pass@example.org", "//example.org",
                    "https://example.org/%0dnext", "https://example.org/%5cother", "ftp://example.org", "https://example.org/%250a"] {
            try await refuse(f, .addLink(pageID: f.manifest.pageIDs[0], bounds: Self.quad(70, 160), target: .web(url: uri)), .unsupportedContent)
        }
        try await refuse(f, .addLink(pageID: f.manifest.pageIDs[0], bounds: Self.quad(70, 160),
            target: .internal(anchor: ReaderAnchor(fitPageID: PageID(rawValue: UUID())))), .revisionConflict)
        try await refuse(f, .addAttachment(pageID: f.manifest.pageIDs[0], fileName: "sample.bin", resourceID: UUID()), .revisionConflict)
    }

    func testAttachmentActualSizeFilenameAndClosedAdmission() throws {
        for name in ["../x", "a/b", "a\\b", ".hidden", "a%2fb", "a:", "a.", "a ", "a\u{202E}txt"] {
            XCTAssertThrowsError(try SelectedAttachmentResource(descriptor: AttachmentDescriptor(resourceID: UUID(), fileName: name,
                declaredBytes: 1), bytes: Data([1])))
        }
        let d = try AttachmentDescriptor(resourceID: UUID(), fileName: "safe.bin", declaredBytes: 2)
        XCTAssertThrowsError(try SelectedAttachmentResource(descriptor: d, bytes: Data([1])))
        XCTAssertThrowsError(try SelectedAttachmentResource(descriptor: d, bytes: Data(repeating: 0, count: Int(AttachmentDescriptor.maximumDeclaredBytes) + 1)))
        let valid = try SelectedAttachmentResource(descriptor: d, bytes: Data([1, 2]))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(valid)) as? [String: Any])
        object["path"] = "/unselected/path"
        XCTAssertThrowsError(try JSONDecoder().decode(SelectedAttachmentResource.self, from: JSONSerialization.data(withJSONObject: object)))
    }

    func testStaleForgedLocatorAndBoundsNeverSelectAnAnnotationByMetadata() async throws {
        let f = try await files(T035Fixture.pdf())
        let token = try await hit(f, at: PDFPoint(x: 60, y: 110), kind: .link).token
        let forged = SelectionToken(sessionID: token.sessionID, revisionID: token.revisionID, pageID: token.pageID,
            engineObjectLocator: "not-an-authority", boundingQuads: token.boundingQuads, contentFingerprint: token.contentFingerprint)
        try await refuse(f, .removeElement(token: forged), .revisionConflict)
        let moved = SelectionToken(sessionID: token.sessionID, revisionID: token.revisionID, pageID: token.pageID,
            engineObjectLocator: token.engineObjectLocator, boundingQuads: [Self.quad(1, 2)], contentFingerprint: token.contentFingerprint)
        try await refuse(f, .removeElement(token: moved), .revisionConflict)
        let stale = SelectionToken(sessionID: token.sessionID, revisionID: RevisionID(rawValue: UUID()), pageID: token.pageID,
            engineObjectLocator: token.engineObjectLocator, boundingQuads: token.boundingQuads, contentFingerprint: token.contentFingerprint)
        try await refuse(f, .removeElement(token: stale), .revisionConflict)
    }

    func testActualAnnotationLockAndVisibilityFlagsAreRespected() async throws {
        let locked = try await files(T035Fixture.pdf(extra: "/F 128"))
        let selected = try await hit(locked, at: PDFPoint(x: 60, y: 110), kind: .link)
        XCTAssertFalse(selected.editability.editable)
        try await refuse(locked, .removeElement(token: selected.token), .unsupportedContent)
        let hidden = try await files(T035Fixture.pdf(extra: "/F 34"))
        let result = try await call(hidden, .hitTest(pageID: hidden.manifest.pageIDs[0], point: PDFPoint(x: 60, y: 110)), inspect: true)
        XCTAssertNil(result.error); XCTAssertEqual(result.contentElements, [])
    }

    func testMalformedActionsAndAttachmentLengthMismatchRefuseBeforeMutation() async throws {
        for bytes in [T035Fixture.pdf(link: "/A << /S /Launch /F (bad) >>"),
                      T035Fixture.pdf(extra: "/AA << /E << /S /JavaScript /JS (bad) >> >>"),
                      T035Fixture.pdf(link: "/Dest [4 0 R /Fit] /A << /S /URI /URI (https://example.org) >>"),
                      try T035Fixture.replacing(T035Fixture.pdf(attachment: true), "/Size 10", "/Size 11"),
                      T035Fixture.pdf(attachment: true, attachmentFileName: "../escape.bin")] {
            let f = try await files(bytes)
            try await refuse(f, .addLink(pageID: f.manifest.pageIDs[0], bounds: Self.quad(70, 160), target: .web(url: "https://example.org")), .unsupportedContent)
        }
    }

    func testDeniedCancelledAndSourceHashMismatchLeaveNoCandidate() async throws {
        let f = try await files(T035Fixture.pdf())
        let command = EditingCommand.addLink(pageID: f.manifest.pageIDs[0], bounds: Self.quad(70, 160), target: .web(url: "https://example.org"))
        try await refuse(f, command, .sourceChanged, wrongHash: true)
        let code = await Task { @MainActor () -> OperationErrorCode? in
            withUnsafeCurrentTask { $0?.cancel() }
            do { _ = try await self.run(f, command); return nil } catch { return (error as? OperationError)?.code }
        }.value
        XCTAssertEqual(code, .cancelled)
        for locked in [false, true] {
            let protected = try await files(T035Fixture.permissionPDF(locked: locked))
            try await refuse(protected, .addLink(pageID: protected.manifest.pageIDs[0], bounds: Self.quad(70, 160),
                target: .web(url: "https://example.org")), locked ? .passwordRequired : .permissionDenied)
        }
    }

    /// Paired independent verifier controls use byte pairs, not a producer's
    /// Boolean. Parent exposes the exact production proof to the test target;
    /// this pure verifier performs no edit, publication or PDFium initialization.
    func testIndependentProofRejectsPairedLossOfMetadataPayloadAndUnselectedAnnotation() throws {
        let original = T035Fixture.pdf()
        let good = T035Fixture.pdf(link: "/A << /S /URI /URI (https://example.com/new) >>")
        try T035Conservation.verify(source: original, candidate: good, pageIndex: 0, annotationIndex: 0, operation: .change)
        for (old, new) in [("catalog-retained", "catalog-damaged!"), ("info-retained", "info-damaged!"), ("unselected-page", "unselected-loss"),
                           ("unrelated-note", "unrelated-LOSS"), ("0.2 0.4", "0.3 0.4")] {
            let damaged = try T035Fixture.replacing(good, old, new)
            XCTAssertNotEqual(damaged, good)
            XCTAssertThrowsError(try T035Conservation.verify(source: original, candidate: damaged,
                pageIndex: 0, annotationIndex: 0, operation: .change))
        }
    }

    func testProductionProofRejectsFitCoercionWrongPageAndEmbeddedPayloadLoss() async throws {
        let source = T035Fixture.pdf(attachment: true), f = try await files(source)
        let selected = try await hit(f, at: PDFPoint(x: 60, y: 110), kind: .link)
        let command = EditingCommand.changeLink(token: selected.token,
            target: .internal(anchor: ReaderAnchor(fitPageID: f.manifest.pageIDs[1])))
        let operation = f.operation(command)
        let good = T035Fixture.pdf(link: "/Dest [4 0 R /Fit]", attachment: true)
        try T035StageVerifier.verify(source: source, candidate: good, operation: operation, manifest: f.manifest)
        let wrongMode = T035Fixture.pdf(link: "/Dest [4 0 R /XYZ 0 0 null]", attachment: true)
        let wrongPage = T035Fixture.pdf(link: "/Dest [3 0 R /Fit]", attachment: true)
        var wrongPayload = good
        let range = try XCTUnwrap(wrongPayload.range(of: T035Fixture.payload))
        wrongPayload[range.lowerBound] ^= 0x80
        for damaged in [wrongMode, wrongPage, wrongPayload] {
            XCTAssertNotEqual(damaged, good)
            XCTAssertThrowsError(try T035StageVerifier.verify(source: source, candidate: damaged,
                operation: operation, manifest: f.manifest)) { XCTAssertEqual(($0 as? OperationError)?.code, .fidelityRequiresReview) }
        }
    }

    func testExactDecimalComparisonDoesNotRoundAwayRetainedDrift() async throws {
        let source = T035Fixture.pdf(extra: "/T035Number 0.200000000000000011")
        let good = T035Fixture.pdf(link: "/A << /S /URI /URI (https://example.com/new) >>", extra: "/T035Number 0.200000000000000011")
        try T035Conservation.verify(source: source, candidate: good, pageIndex: 0, annotationIndex: 0, operation: .change)
        let bad = try T035Fixture.replacing(good, "0.200000000000000011", "0.200000000000000012")
        XCTAssertThrowsError(try T035Conservation.verify(source: source, candidate: bad, pageIndex: 0, annotationIndex: 0, operation: .change))
        let duplicate = T035Fixture.pdf(extra: "/NM (duplicate)")
        XCTAssertThrowsError(try T035PDFSyntax(duplicate))
        let attachment = T035Fixture.pdf(attachment: true)
        XCTAssertNoThrow(try T035PDFSyntax(attachment))
        // Ten payload bytes plus separator LF: 11 is syntactically valid.
        // 12 overruns into endstream while keeping the token width unchanged.
        let badLength = try T035Fixture.replacing(attachment, "/Length 10", "/Length 12")
        XCTAssertThrowsError(try T035PDFSyntax(badLength))
        let declaredSizeMismatch = try T035Fixture.replacing(attachment, "/Length 10", "/Length 11")
        XCTAssertNoThrow(try T035PDFSyntax(declaredSizeMismatch))
        let f = try await files(declaredSizeMismatch)
        let operation = f.operation(.hitTest(pageID: f.manifest.pageIDs[0], point: PDFPoint(x: 30, y: 310)))
        let originalInventory = try T035AnnotationInventory(bytes: attachment, manifest: f.manifest, operation: operation, safePoint: {})
        XCTAssertTrue(originalInventory.entries.contains { $0.element.kind == .attachment })
        // The real inventory must reject EmbeddedFile /Params /Size 10 when
        // the syntactically admitted stream now contains 11 decoded bytes.
        XCTAssertThrowsError(try T035AnnotationInventory(bytes: declaredSizeMismatch, manifest: f.manifest,
            operation: operation, safePoint: {})) { XCTAssertEqual(($0 as? OperationError)?.code, .unsupportedContent) }
    }

    func testBoundedIndependentFlateStoredFixedDynamicAndMalformedControls() throws {
        for vector in T035FlateVectors.all {
            XCTAssertEqual(try T035Flate.decode(vector.encoded, limit: vector.expected.count), vector.expected, vector.name)
            XCTAssertThrowsError(try T035Flate.decode(vector.encoded, limit: vector.expected.count - 1), vector.name)
            var checksum = vector.encoded; checksum[checksum.count - 1] ^= 1
            XCTAssertThrowsError(try T035Flate.decode(checksum, limit: vector.expected.count), vector.name)
            XCTAssertThrowsError(try T035Flate.decode(Data(vector.encoded.dropLast()), limit: vector.expected.count), vector.name)
        }
        var cancelled = 0
        XCTAssertThrowsError(try T035Flate.decode(T035FlateVectors.all[2].encoded,
            limit: T035FlateVectors.all[2].expected.count, safePoint: {
                cancelled += 1; throw OperationError(code: .cancelled)
            })) { XCTAssertEqual(($0 as? OperationError)?.code, .cancelled) }
        XCTAssertEqual(cancelled, 1)
    }

    func testWireMembershipUsesObservedTokensAndKeepsExistingWireLimit() async throws {
        let f = try await files(T035Fixture.pdf())
        let element = try await hit(f, at: PDFPoint(x: 60, y: 110), kind: .link)
        let operation = f.operation(.hitTest(pageID: f.manifest.pageIDs[0], point: PDFPoint(x: 60, y: 110)))
        try LinkAttachmentWireAdmission.validateInspection([element], sourceHash: T035Files.hash(f.original), operation: operation, manifest: f.manifest)
        XCTAssertThrowsError(try LinkAttachmentWireAdmission.validateInspection([element, element], sourceHash: T035Files.hash(f.original),
            operation: operation, manifest: f.manifest))
        XCTAssertThrowsError(try LinkAttachmentWireAdmission.validateInspection([element], sourceHash: String(repeating: "0", count: 64),
            operation: operation, manifest: f.manifest))
        let bytes = Data(repeating: 1, count: LinkAttachmentWireAdmission.maximumInlineResourceBytes + 1)
        let d = try AttachmentDescriptor(resourceID: UUID(), fileName: "selected.bin", declaredBytes: Int64(bytes.count))
        let resource = try SelectedAttachmentResource(descriptor: d, bytes: bytes)
        let add = f.operation(.addAttachment(pageID: f.manifest.pageIDs[0], fileName: d.fileName, resourceID: d.resourceID))
        XCTAssertThrowsError(try LinkAttachmentWireAdmission.validate(operation: add, manifest: f.manifest, resources: [resource], mutation: true)) {
            XCTAssertEqual(($0 as? OperationError)?.code, .resourceLimit)
        }
        XCTAssertEqual(WorkerTransportCodec.maximumWireBytes, 1024 * 1024)
    }

    private static func quad(_ x: Double, _ y: Double) -> PDFQuad {
        PDFQuad(lowerLeft: PDFPoint(x: x, y: y), lowerRight: PDFPoint(x: x + 80, y: y),
            upperRight: PDFPoint(x: x + 80, y: y + 20), upperLeft: PDFPoint(x: x, y: y + 20))
    }
    /// Fixed T035 literal objects, with two distinct page occurrences sharing
    /// the same FS/EF and page stream. No SDK-generated expected output.
    private static func attachmentRemovalFixture(info: Bool = true, ids: String? = nil, selectedPage: Int = 0,
                                                selectedExtra: String = "", retainedExtra: String = "",
                                                catalogExtra: String = "", duplicate: Bool = false) throws -> Data {
        let source = T035Fixture.pdf(attachment: true)
        var objects: [Data] = try (1...11).map { number in
            let header = try XCTUnwrap(source.range(of: Data("\(number) 0 obj\n".utf8)))
            let end = try XCTUnwrap(source.range(of: Data("\nendobj\n".utf8), in: header.upperBound..<source.endIndex))
            return source.subdata(in: header.upperBound..<end.lowerBound)
        }
        // Removing /Info must not accidentally turn its still-live object into
        // an unreachable-object refusal fixture. Retain it as unrelated data.
        let retainedInfo = info ? "" : "/T044PrivateInfo 8 0 R"
        objects[0] = Data("<< /Type /Catalog /Pages 2 0 R /T035Private << /Canary (catalog-retained) >> /T044FS 10 0 R /T044EF 11 0 R \(retainedInfo) \(catalogExtra) >>".utf8)
        for page in 0...1 {
            let base = page == 0 ? "6 0 R 7 0 R" : ""
            let attachment = page == selectedPage ? "9 0 R" : "12 0 R\(duplicate ? " 9 0 R" : "")"
            let canary = page == 0 ? "selected-page" : "unselected-page"
            objects[page + 2] = Data("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Resources << >> /Contents 5 0 R /Annots [\(base) \(attachment)] /T035Canary (\(canary)) >>".utf8)
        }
        objects[8] = Data("<< /Type /Annot /Subtype /FileAttachment /Rect [20 300 40 320] /FS 10 0 R /Contents (selected attachment) \(selectedExtra) >>".utf8)
        objects.append(Data("<< /Type /Annot /Subtype /FileAttachment /Rect [80 300 100 320] /FS 10 0 R /Contents (retained attachment) \(retainedExtra) >>".utf8))
        let bytes = T035Fixture.write(objects, trailerID: ids)
        return info ? bytes : try T035Fixture.replacing(bytes, "/Info 8 0 R", String(repeating: " ", count: "/Info 8 0 R".utf8.count))
    }

    private func files(_ bytes: Data, manifest: PageManifest? = nil) async throws -> T035Files {
        let f = try T035Files(bytes: bytes, manifest: manifest)
        addTeardownBlock { @MainActor in try self.finish(f) }
        return f
    }
    private func finish(_ f: T035Files) throws {
        try f.close(retaining: f.retainForDiagnosis || (testRun?.failureCount ?? 1) > 0)
    }
    private func hit(_ f: T035Files, at point: PDFPoint, kind: EditingElementKind) async throws -> ContentElement {
        let reply = try await call(f, .hitTest(pageID: f.manifest.pageIDs[0], point: point), inspect: true)
        XCTAssertNil(reply.error)
        return try XCTUnwrap(reply.contentElements?.first { $0.kind == kind })
    }
    private func run(_ f: T035Files, _ command: EditingCommand, resources: [SelectedAttachmentResource] = []) async throws -> Data {
        let reply = try await call(f, command, resources: resources)
        if let error = reply.error { f.retainForDiagnosis = true; throw error }
        let receipt = try XCTUnwrap(reply.stage, "Refusal/empty receipt is not a positive mutation")
        let output = try f.readStage()
        XCTAssertFalse(output.isEmpty); XCTAssertNotEqual(output, f.original)
        XCTAssertEqual(receipt.byteCount, Int64(output.count)); XCTAssertEqual(receipt.contentHash, T035Files.hash(output))
        XCTAssertEqual(try Data(contentsOf: f.sourceURL), f.original)
        _ = try T035Readback.read(output)
        return output
    }
    private func refuse(_ f: T035Files, _ command: EditingCommand, _ code: OperationErrorCode, wrongHash: Bool = false) async throws {
        do {
            let reply = try await call(f, command, wrongHash: wrongHash)
            XCTAssertEqual(reply.error?.code, code); XCTAssertNil(reply.stage)
        } catch { XCTAssertEqual((error as? OperationError)?.code, code) }
        XCTAssertTrue(try f.readStage().isEmpty); XCTAssertEqual(try Data(contentsOf: f.sourceURL), f.original)
    }
    private func call(_ f: T035Files, _ command: EditingCommand, inspect: Bool = false,
                      resources: [SelectedAttachmentResource] = [], wrongHash: Bool = false, qualification: String? = nil) async throws -> FoundationStageReply {
        guard f.drained else { throw OperationError(code: .recoveryRequired) }
        try f.stage.truncate(atOffset: 0)
        let request = try f.request(command, inspect: inspect, resources: resources, wrongHash: wrongHash)
        let client = DocumentWorkerClient()
        defer { client.close() }
        if let qualification {
            client.armFoundationForQualification(try XCTUnwrap(FoundationQualificationMode(rawValue: qualification)))
        }
        f.drained = false
        do {
            let reply = try await client.execute(request, credential: nil, sources: [f.source], stages: inspect ? [] : [f.stage])
            f.drained = client.foundationDrained
            guard f.drained else { throw OperationError(code: .recoveryRequired) }
            let cleanup = try XCTUnwrap(reply.cleanup)
            try cleanup.validate(for: request)
            return reply
        } catch {
            f.drained = client.foundationDrained
            throw error
        }
    }
}

@MainActor private final class T035Files {
    let root: URL, sourceURL: URL, source: FileHandle, stage: FileHandle
    let original: Data, manifest: PageManifest
    let session = SessionID(rawValue: UUID()), revision = RevisionID(rawValue: UUID())
    var drained = true
    var retainForDiagnosis = false
    init(bytes: Data, manifest: PageManifest?) throws {
        let environment = ProcessInfo.processInfo.environment
        let temp = environment["T035_TEST_TMPDIR"] ?? FileManager.default.temporaryDirectory
            .resolvingSymlinksInPath().appendingPathComponent(".scratch", isDirectory: true).path
        guard URL(fileURLWithPath: temp).pathComponents.contains(".scratch") else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let root = URL(fileURLWithPath: temp).appendingPathComponent("t035-" + UUID().uuidString)
        let inputURL = root.appendingPathComponent("source.pdf")
        var input: Int32 = -1, output: Int32 = -1
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try bytes.write(to: inputURL, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: inputURL.path)
            input = Darwin.open(inputURL.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
            output = Darwin.open(root.appendingPathComponent("stage.pdf").path, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard input >= 0, output >= 0 else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            if input >= 0 { Darwin.close(input) }; if output >= 0 { Darwin.close(output) }
            try? FileManager.default.removeItem(at: root); throw error
        }
        self.root = root; sourceURL = inputURL; original = bytes
        self.manifest = manifest ?? PageManifest(pageIDs: [PageID(rawValue: UUID()), PageID(rawValue: UUID())])
        source = FileHandle(fileDescriptor: input, closeOnDealloc: false)
        stage = FileHandle(fileDescriptor: output, closeOnDealloc: false)
    }
    func request(_ command: EditingCommand, inspect: Bool, resources: [SelectedAttachmentResource], wrongHash: Bool) throws -> FoundationStageRequest {
        let operation = self.operation(command)
        let hash = wrongHash ? String(repeating: "0", count: 64) : Self.hash(original)
        let selected = WorkerSourceDescriptor(operationID: operation.operationID, sessionID: session,
            revision: RevisionBinding(revisionID: revision, contentHash: hash),
            identity: SourceIdentity(resourceIdentifier: try identity(source), contentHash: hash), byteCount: Int64(original.count))
        let transport = WorkerTransportRequest(schemaVersion: 1, operation: operation, sources: [selected],
            stage: WorkerStageDescriptor(stageID: UUID(), resourceIdentifier: try identity(stage), byteLimit: WorkerTransportCodec.maximumStageBytes))
        var request = FoundationStageRequest(transport: transport, manifest: manifest, phase: inspect ? .contentInspect : .contentEdit)
        request.linkAttachmentResources = resources
        return request
    }
    func operation(_ command: EditingCommand) -> OperationRequest {
        OperationRequest(operationID: UUID(), sessionID: session, expectedRevisionID: revision,
            command: .content(command: command), idempotencyKey: UUID())
    }
    private func identity(_ file: FileHandle) throws -> Data {
        var s = stat(); guard fstat(file.fileDescriptor, &s) == 0 else { throw CocoaError(.fileReadUnknown) }
        return Data([UInt64(UInt32(bitPattern: s.st_dev)), UInt64(s.st_ino)].flatMap { value in
            (0..<8).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
        })
    }
    static func hash(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
    func readStage() throws -> Data {
        var s = stat(); guard fstat(stage.fileDescriptor, &s) == 0, s.st_size >= 0,
            s.st_size <= WorkerTransportCodec.maximumStageBytes else { throw CocoaError(.fileReadCorruptFile) }
        var data = Data(count: Int(s.st_size))
        let n = data.withUnsafeMutableBytes { pread(stage.fileDescriptor, $0.baseAddress, $0.count, 0) }
        guard n == data.count else { throw CocoaError(.fileReadUnknown) }; return data
    }
    func close(retaining: Bool) throws {
        guard drained else { throw OperationError(code: .recoveryRequired) }
        defer { if !retaining { try? FileManager.default.removeItem(at: root) } }
        defer { try? stage.close() }; try source.close()
    }
}

private nonisolated enum T035Readback {
    nonisolated struct Link: Equatable { let uri: String?; let mode: String?; let destinationPage: Int?; let x: Double?; let y: Double?; let unspecifiedZoom: Bool }
    nonisolated struct Facts: Equatable { var links: [Link] = []; var attachments: [Data] = []; var fileNames: [String] = []; var notes: [String] = []; var canaries: [String] = [] }
    static func read(_ bytes: Data) throws -> Facts {
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        let d = try XCTUnwrap(CGPDFDocument(provider))
        XCTAssertEqual(d.numberOfPages, 2)
        var facts = Facts()
        if let info = d.info {
            facts.canaries.append(try text(info, "Title")); facts.canaries.append(try text(info, "T035Private"))
        }
        for ordinal in 0..<d.numberOfPages {
            let page = try XCTUnwrap(d.page(at: ordinal + 1)?.dictionary)
            facts.canaries.append(try text(page, "T035Canary"))
            var annots: CGPDFArrayRef?
            if !CGPDFDictionaryGetArray(page, "Annots", &annots) { continue }
            let array = try XCTUnwrap(annots)
            for i in 0..<CGPDFArrayGetCount(array) {
                var annotation: CGPDFDictionaryRef?
                XCTAssertTrue(CGPDFArrayGetDictionary(array, i, &annotation))
                let a = try XCTUnwrap(annotation)
                var kind: UnsafePointer<CChar>?
                XCTAssertTrue(CGPDFDictionaryGetName(a, "Subtype", &kind))
                switch String(cString: try XCTUnwrap(kind)) {
                case "Link":
                    var action: CGPDFDictionaryRef?, dest: CGPDFArrayRef?
                    if CGPDFDictionaryGetDictionary(a, "A", &action), let action {
                        var type: UnsafePointer<CChar>?
                        XCTAssertTrue(CGPDFDictionaryGetName(action, "S", &type))
                        if String(cString: try XCTUnwrap(type)) == "URI" {
                            facts.links.append(Link(uri: try text(action, "URI"), mode: nil, destinationPage: nil, x: nil, y: nil, unspecifiedZoom: false)); continue
                        }
                        XCTAssertTrue(CGPDFDictionaryGetArray(action, "D", &dest))
                    } else { XCTAssertTrue(CGPDFDictionaryGetArray(a, "Dest", &dest)) }
                    let destination = try XCTUnwrap(dest)
                    var target: CGPDFDictionaryRef?, mode: UnsafePointer<CChar>?
                    XCTAssertTrue(CGPDFArrayGetDictionary(destination, 0, &target)); XCTAssertTrue(CGPDFArrayGetName(destination, 1, &mode))
                    let targetPage = (0..<d.numberOfPages).first { d.page(at: $0 + 1)?.dictionary == target }
                    let kind = String(cString: try XCTUnwrap(mode))
                    var x: CGPDFReal = 0, y: CGPDFReal = 0, zoom: CGPDFObjectRef?
                    if kind == "XYZ" {
                        XCTAssertEqual(CGPDFArrayGetCount(destination), 5)
                        XCTAssertTrue(CGPDFArrayGetNumber(destination, 2, &x)); XCTAssertTrue(CGPDFArrayGetNumber(destination, 3, &y))
                        XCTAssertTrue(CGPDFArrayGetObject(destination, 4, &zoom))
                    } else { XCTAssertEqual(kind, "Fit"); XCTAssertEqual(CGPDFArrayGetCount(destination), 2) }
                    facts.links.append(Link(uri: nil, mode: kind, destinationPage: targetPage, x: kind == "XYZ" ? Double(x) : nil,
                        y: kind == "XYZ" ? Double(y) : nil, unspecifiedZoom: zoom.map { CGPDFObjectGetType($0) == .null } ?? false))
                case "FileAttachment":
                    var fs: CGPDFDictionaryRef?, ef: CGPDFDictionaryRef?, stream: CGPDFStreamRef?
                    XCTAssertTrue(CGPDFDictionaryGetDictionary(a, "FS", &fs))
                    let specification = try XCTUnwrap(fs)
                    facts.fileNames.append(try text(specification, "UF"))
                    XCTAssertTrue(CGPDFDictionaryGetDictionary(specification, "EF", &ef))
                    XCTAssertTrue(CGPDFDictionaryGetStream(try XCTUnwrap(ef), "F", &stream))
                    var format = CGPDFDataFormat.raw
                    facts.attachments.append(try XCTUnwrap(CGPDFStreamCopyData(try XCTUnwrap(stream), &format)) as Data)
                case "Text": facts.notes.append(try text(a, "Contents"))
                default: XCTFail("Unexpected generated annotation")
                }
            }
        }
        return facts
    }
    private static func text(_ d: CGPDFDictionaryRef, _ key: String) throws -> String {
        var value: CGPDFStringRef?
        XCTAssertTrue(CGPDFDictionaryGetString(d, key, &value))
        return try XCTUnwrap(CGPDFStringCopyTextString(try XCTUnwrap(value))) as String
    }
}
