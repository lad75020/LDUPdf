import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import ImageIO
import PDFKit
import XCTest
@testable import LDUPdf

/// Authored before the T034 implementation. Requires the HANDOFF bridge/wire
/// integration and signed worker. No acceptance or execution is claimed here.
@MainActor final class ImageEditingServiceTests: XCTestCase {
    func testSelectedPNGTopDownRowsSurviveDecodeAndEncoding() throws {
        let resource = try T034Fixture.resource()
        // Independent four-color source rows: blue/red, then yellow/white.
        // The PDFium buffer contract is top-down BGRA, not a flipped image.
        let expected = Data([255,0,0,255, 0,0,255,255, 0,255,255,255, 255,255,255,255])
        let decoded = try T034Raster.decode(resource.bytes, format: .png, width: 2, height: 2)
        XCTAssertEqual(decoded.bgra, expected)
        let encoded = try T034Raster.png(decoded)
        XCTAssertEqual(try T034Raster.decode(encoded, format: .png, width: 2, height: 2).bgra, expected)
    }

    func testMixedTextAndPathBeforeImageKeepNativeOccurrenceAndRetainedPaint() async throws {
        let input = T034Fixture.pdf(mixed: true)
        let f = try await T034Files.make(rotated: false, bytes: input), client = DocumentWorkerClient()
        do {
            let selected = try await f.hit(client, x: 30, y: 40)
            let reply = try await f.execute(client, .moveImage(token: selected.token, bounds: T034Fixture.quad(20, 90)))
            let output = try await f.success(reply)
            XCTAssertTrue(PDFDocument(data: output)?.page(at: 0)?.string?.contains("KEEP_MIXED") == true)
            XCTAssertGreaterThan(try T034Fixture.pixel(output, x: 30, y: 100).red, 240)
            let before = try T034Observation.observe(input, selectedPage: 0, safePoint: {})
            let after = try T034Observation.observe(output, selectedPage: 0, safePoint: {})
            try ImageEditingVerifier.verify(before, after, page: 0, selected: 0,
                expected: T034ExpectedImage(matrix: T034Matrix([40,0,0,20,20,90]), crop: T034Observation.unit,
                    pixels: after.images[0].pixels(), originalJPEG: nil, unchangedGraph: before.images[0].graph), removing: false)
            let damaged = try T035Fixture.replacing(output, "KEEP_MIXED", "LOST_MIXED")
            XCTAssertThrowsError(try ImageEditingVerifier.verify(before, T034Observation.observe(damaged, selectedPage: 0, safePoint: {}), page: 0, selected: 0,
                expected: T034ExpectedImage(matrix: T034Matrix([40,0,0,20,20,90]), crop: T034Observation.unit,
                    pixels: after.images[0].pixels(), originalJPEG: nil, unchangedGraph: before.images[0].graph), removing: false))
            client.close(); try await f.close()
        } catch { client.close(); try? await f.close(); throw error }
    }
    func testAddImageWritesRealImagePixelsAndPreservesUnselectedResource() async throws {
        try await withImageFiles { f, client in
            let resource = try T034Fixture.resource()
            let reply = try await f.execute(client, .addImage(pageID: f.pages[0], bounds: T034Fixture.quad(140, 30), resourceID: resource.resourceID), resources: [resource])
            let out = try await f.success(reply)
            XCTAssertEqual(try T034Observation.observe(out, selectedPage: 0, safePoint: {}).images.count, 3)
            XCTAssertTrue(try T034Fixture.pixel(out, x: 150, y: 45).blue > 240)
            XCTAssertGreaterThan(try T034Fixture.pixel(out, x: 150, y: 35).red, 240)
            XCTAssertLessThan(try T034Fixture.pixel(out, x: 150, y: 35).blue, 20)
            try T034Fixture.assertCanaries(source: f.bytes, candidate: out)
        }
    }
    func testReplaceIsolatesOneSharedXObjectOccurrence() async throws {
        try await withImageFiles { f, client in
            let chosen = try await f.hit(client, x: 30, y: 40)
            let other = try await f.hit(client, x: 100, y: 40)
            guard case .image(let a) = chosen.payload, case .image(let b) = other.payload else { return XCTFail("real images required") }
            XCTAssertNotEqual(a.occurrenceID, b.occurrenceID); XCTAssertEqual(a.resourceID, b.resourceID)
            let resource = try T034Fixture.resource()
            let reply = try await f.execute(client, .replaceImage(token: chosen.token, resourceID: resource.resourceID), resources: [resource])
            let out = try await f.success(reply)
            XCTAssertGreaterThan(try T034Fixture.pixel(out, x: 30, y: 45).blue, 240)
            XCTAssertGreaterThan(try T034Fixture.pixel(out, x: 100, y: 40).red, 240)
            try T034Fixture.assertCanaries(source: f.bytes, candidate: out)
        }
    }
    func testIntrinsicCropBeforeTransformOnRotatedCroppedPage() async throws {
        try await withImageFiles(rotated: true) { f, client in
            let chosen = try await f.hit(client, x: 30, y: 40)
            let reply = try await f.execute(client, .cropImage(token: chosen.token,
                crop: PDFRect(x: 0.5, y: 0, width: 0.5, height: 1)))
            let out = try await f.success(reply)
            // PDF user coordinates, not display coordinates after /Rotate 90.
            XCTAssertGreaterThan(try T034Fixture.pixel(out, x: 25, y: 40).green, 240)
            XCTAssertLessThan(try T034Fixture.pixel(out, x: 25, y: 40).red, 20)
            XCTAssertGreaterThan(try T034Fixture.pixel(out, x: 55, y: 40).red, 240)
            XCTAssertGreaterThan(try T034Fixture.pixel(out, x: 100, y: 40).red, 240)
            try T034Fixture.assertCanaries(source: f.bytes, candidate: out)
        }
    }
    func testRotateUsesFiniteCenterTransformAndRetainsPixels() async throws {
        try await withImageFiles { f, client in
            let chosen = try await f.hit(client, x: 30, y: 40)
            let reply = try await f.execute(client, .rotateImage(token: chosen.token, degrees: 90))
            let out = try await f.success(reply)
            // Original [20,30,60,50] -> [30,20,50,60], CCW about center.
            XCTAssertGreaterThan(try T034Fixture.pixel(out, x: 40, y: 23).red, 240)
            XCTAssertGreaterThan(try T034Fixture.pixel(out, x: 23, y: 40).green, 240)
            try T034Fixture.assertCanaries(source: f.bytes, candidate: out)
        }
    }
    func testMoveRetainsImageDimensionsAndSharedPayload() async throws {
        try await withImageFiles { f, client in
            let chosen = try await f.hit(client, x: 30, y: 40)
            let reply = try await f.execute(client, .moveImage(token: chosen.token, bounds: T034Fixture.quad(20, 90)))
            let out = try await f.success(reply)
            XCTAssertGreaterThan(try T034Fixture.pixel(out, x: 30, y: 100).red, 240)
            XCTAssertGreaterThan(try T034Fixture.pixel(out, x: 30, y: 40).green, 240)
            XCTAssertEqual(try T034Fixture.imagePayloads(out, page: 1)["Shared"], try T034Fixture.imagePayloads(f.bytes, page: 1)["Shared"])
            try T034Fixture.assertCanaries(source: f.bytes, candidate: out)
        }
    }
    func testExtractionReturnsValidatedPrivatePNGWithOriginalPixelSize() async throws {
        try await withImageFiles { f, client in
            let chosen = try await f.hit(client, x: 30, y: 40), selection = UUID()
            let reply = try await f.execute(client, .extractImage(token: chosen.token), destination: selection)
            XCTAssertNil(reply.error)
            let artifact = try XCTUnwrap(reply.imageExtraction)
            let data = try await f.read(f.stage)
            XCTAssertEqual(artifact.destinationSelectionID, selection)
            XCTAssertEqual(artifact.format, .png); XCTAssertEqual(artifact.pixelWidth, 2); XCTAssertEqual(artifact.pixelHeight, 2)
            XCTAssertEqual(artifact.sha256, T034Fixture.hash(data)); XCTAssertEqual(artifact.byteCount, data.count)
            let image = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
            let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(image, 0, nil))
            XCTAssertEqual(decoded.width, 2); XCTAssertEqual(decoded.height, 2)
            let original = try await f.read(f.source); XCTAssertEqual(original, f.bytes)
        }
    }
    func testRemoveDeletesChosenOccurrenceAndLeavesSharedCanary() async throws {
        try await withImageFiles { f, client in
            let chosen = try await f.hit(client, x: 30, y: 40)
            let reply = try await f.execute(client, .removeElement(token: chosen.token))
            let out = try await f.success(reply)
            XCTAssertGreaterThan(try T034Fixture.pixel(out, x: 30, y: 40).green, 240)
            XCTAssertGreaterThan(try T034Fixture.pixel(out, x: 100, y: 40).red, 240)
            try T034Fixture.assertCanaries(source: f.bytes, candidate: out)
        }
    }
    func testStaleWrongPageForgedObjectAndFingerprintRefuseWithoutSourceChanges() async throws {
        for mutation in 0..<6 {
            try await withImageFiles { f, client in
                let hit = try await f.hit(client, x: 30, y: 40), t = hit.token
                let forged = SelectionToken(sessionID: mutation == 0 ? SessionID(rawValue: UUID()) : t.sessionID,
                    revisionID: mutation == 1 ? RevisionID(rawValue: UUID()) : t.revisionID,
                    pageID: mutation == 2 ? f.pages[1] : t.pageID,
                    engineObjectLocator: mutation == 3 ? "t034-image-v1:0:999:forged" : t.engineObjectLocator,
                    boundingQuads: mutation == 5 ? [T034Fixture.quad(140,90)] : t.boundingQuads, contentFingerprint: mutation == 4 ? String(repeating: "0", count: 64) : t.contentFingerprint)
                try await refuses(.revisionConflict, f) {
                    try await f.execute(client, .removeElement(token: forged))
                }
            }
        }
    }
    func testMaliciousImageMismatchAndUnselectedResourceRefuse() async throws {
        try await withImageFiles { f, client in
            let resource = try T034Fixture.resource()
            try await refuses(.permissionDenied, f) {
                try await f.execute(client, .addImage(pageID: f.pages[0], bounds: T034Fixture.quad(140, 30), resourceID: UUID()), resources: [resource])
            }
        }
        for bytes in [Data("not an image".utf8), Data([0x89,0x50,0x4e,0x47,0x0d,0x0a,0x1a,0x0a])] {
            try await withImageFiles { f, client in
                let resource = try SelectedImageResource(resourceID: UUID(), bytes: bytes, format: .png, pixelWidth: 2, pixelHeight: 2)
                let reply = try await f.execute(client, .addImage(pageID: f.pages[0], bounds: T034Fixture.quad(140, 30), resourceID: resource.resourceID), resources: [resource])
                XCTAssertNotNil(reply.error); try await f.refused(reply)
            }
        }
    }
    func testMalformedCropTransformAndDeniedOrUnselectedExtractionRefuse() async throws {
        for crop in [PDFRect(x: -0.1, y: 0, width: 1, height: 1), PDFRect(x: 0, y: 0, width: 2, height: 1)] {
            try await withImageFiles { f, client in
                let token = try await f.hit(client, x: 30, y: 40).token
                let reply = try await f.execute(client, .cropImage(token: token, crop: crop))
                XCTAssertNotNil(reply.error); try await f.refused(reply)
            }
        }
        try await withImageFiles { f, client in
            let token = try await f.hit(client, x: 30, y: 40).token
            try await refuses(.permissionDenied, f) {
                try await f.execute(client, .extractImage(token: token))
            }
            let crossed = PDFQuad(lowerLeft: PDFPoint(x: 20,y: 20), lowerRight: PDFPoint(x: 40,y: 40),
                upperRight: PDFPoint(x: 20,y: 40), upperLeft: PDFPoint(x: 40,y: 20))
            do { _ = try await f.execute(client, .moveImage(token: token, bounds: crossed)); XCTFail("invalid quad must refuse") }
            catch { XCTAssertNotNil(error as? OperationError) }
        }

    }
    func testCancellationAfterNativeEntryLeavesEmptyStageAndUnchangedSource() async throws {
        try await withImageFiles { f, client in
            let token = try await f.hit(client, x: 30, y: 40).token
            let request = try f.request(.removeElement(token: token))
            client.armFoundationForQualification(.nativeEntered)
            let job = Task { try await client.execute(request, credential: nil, sources: [f.source], stages: [f.stage]) }
            var reached = false
            for _ in 0..<240 {
                do {
                    if try await client.controlFoundationForQualification(request.transport.operation.operationID, action: "observe")?.phase == .nativeHeld { reached = true; break }
                } catch let failure as OperationError { if failure.code != .resourceLimit { throw failure } }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertTrue(reached)
            job.cancel()
            do { _ = try await job.value; XCTFail("cancelled edit succeeded") }
            catch let failure as OperationError { XCTAssertEqual(failure.code, .cancelled) }
            var recovered = false
            for _ in 0..<240 {
                do { try await client.recover(); recovered = true; break }
                catch let failure as OperationError { if failure.code != .recoveryRequired { throw failure } }
                try await Task.sleep(for: .milliseconds(25))
            }
            XCTAssertTrue(recovered); XCTAssertTrue(client.foundationDrained)
            let stage = try await f.read(f.stage), source = try await f.read(f.source)
            XCTAssertTrue(stage.isEmpty); XCTAssertEqual(source, f.bytes)
        }
    }

    func testActualProtectedCopyDenialRefusesExtractionBeforeTokenResolution() async throws {
        let pdf = try XCTUnwrap(PDFDocument(data: T034Fixture.pdf()))
        let protected = try XCTUnwrap(pdf.dataRepresentation(options: [PDFDocumentWriteOption.userPasswordOption: "T034-user", PDFDocumentWriteOption.ownerPasswordOption: "T034-owner",
            PDFDocumentWriteOption.accessPermissionsOption: NSNumber(value: PDFAccessPermissions.allowsDocumentChanges.rawValue)]))
        let f = try await T034Files.make(rotated: false, bytes: protected), client = DocumentWorkerClient()
        defer { client.close() }
        do {
            let token = SelectionToken(sessionID:f.descriptor.sessionID,revisionID:f.descriptor.revision.revisionID,pageID:f.pages[0],
                engineObjectLocator:"selected-image",boundingQuads:[T034Fixture.quad(20,30)],contentFingerprint:String(repeating:"0",count:64))
            let request = try f.request(.extractImage(token:token),destination:UUID())
            let reply = try await client.execute(request,credential:EphemeralPDFCredential(password:"T034-owner"),sources:[f.source],stages:[f.stage])
            XCTAssertEqual(reply.error?.code,OperationErrorCode.permissionDenied); try await f.refused(reply); try await f.close()
        } catch { try? await f.close(); throw error }
    }

    func testExtractionPublishesThroughExistingNoOverwritePublisherAndRefusesCollisions() async throws {
        try await withImageFiles { f,client in
            let hit = try await f.hit(client,x:30,y:40)
            let selection = UUID()
            let reply = try await f.execute(client,.extractImage(token:hit.token),destination:selection)
            XCTAssertNil(reply.error)
            let artifact = try XCTUnwrap(reply.imageExtraction)
            let source = FileAccessSelection(id:UUID(),selectedURL:f.root.appendingPathComponent("source.pdf"),role:.sourceRead)
            let fingerprint = try await FileGrantStore().readSnapshot(for:source,operationID:UUID()).fingerprint
            let publisher = OutputPublisher(grants:FileGrantStore(),privateWorkspaceURL:f.root,
                ioObserver:FileAccessNoopIOObserver(),diagnostics:T034Diagnostics())
            let verified = OutputVerifiedFileArtifact(url:f.root.appendingPathComponent("private-stage"),sha256:artifact.sha256,
                byteCount:Int64(artifact.byteCount),verificationID:UUID())
            let output = f.root.appendingPathComponent("image.png")
            let receipt = try await publisher.publish(OutputPublicationRequest(transactionID:UUID(),source:source,expectedSource:fingerprint,
                destination:FileAccessSelection(id:selection,selectedURL:output,role:.outputWrite),artifact:verified,intent:.newCopy))
            XCTAssertEqual(receipt.outputSHA256,artifact.sha256)
            let saved = try Data(contentsOf:output); XCTAssertEqual(T034Fixture.hash(saved),artifact.sha256)
            for collision in [output,f.root.appendingPathComponent("source.pdf")] {
                let original = try Data(contentsOf:collision)
                do {
                    _ = try await publisher.publish(OutputPublicationRequest(transactionID:UUID(),source:source,expectedSource:fingerprint,
                        destination:FileAccessSelection(id:UUID(),selectedURL:collision,role:.outputWrite),artifact:verified,intent:.newCopy))
                    XCTFail("existing destination overwritten")
                } catch let failure as OperationError { XCTAssertEqual(failure.code,.nameCollision) }
                XCTAssertEqual(try Data(contentsOf:collision),original)
            }
        }
    }

    func testIndependentComparatorRejectsPairedUnselectedPixelsAndMetadataLoss() async throws {
        try await withImageFiles { f,client in
            let token = try await f.hit(client,x:30,y:40).token
            let reply = try await f.execute(client,.moveImage(token:token,bounds:T034Fixture.quad(20,90)))
            let output = try await f.success(reply)
            // Exact source/candidate bytes are fixture artifacts, independent of
            // the producer flags. Expected placement and pixels are test literals.
            try f.bytes.write(to:f.root.appendingPathComponent("before.pdf"),options:.withoutOverwriting)
            try output.write(to:f.root.appendingPathComponent("after.pdf"),options:.withoutOverwriting)
            let before = try T034Observation.observe(f.bytes,selectedPage:0,safePoint:{})
            let expected = T034ExpectedImage(matrix:try T034Matrix([40,0,0,20,20,90]),crop:PDFRect(x:0,y:0,width:1,height:1),
                pixels:try T034Raster.raw(Data([255,0,0,255,0,0,255,0,0,255,0,0]),width:2,height:2,gray:false),originalJPEG:nil,unchangedGraph:before.images[0].graph)
            let after = try T034Observation.observe(output,selectedPage:0,safePoint:{})
            try ImageEditingVerifier.verify(before,after,page:0,selected:0,expected:expected,removing:false)
            let old = Data("T034 synthetic resource canary".utf8), changed = Data("T034 synthetic resource damage".utf8)
            var metadataLoss = output
            let range = try XCTUnwrap(metadataLoss.range(of:old)); XCTAssertEqual(old.count,changed.count)
            metadataLoss.replaceSubrange(range,with:changed)
            try metadataLoss.write(to:f.root.appendingPathComponent("metadata-loss.pdf"),options:.withoutOverwriting)
            XCTAssertThrowsError(try ImageEditingVerifier.verify(before,T034Observation.observe(metadataLoss,selectedPage:0,safePoint:{}),
                page:0,selected:0,expected:expected,removing:false))
            // Paired independently authored controls preserve the requested move
            // and the selected red image. Only an unselected same-page occurrence
            // or the second page turns blue. A selected-image-only oracle would
            // accept these losses, so these assertions protect conservation.
            let control = T034Fixture.pdf(moved:true)
            try ImageEditingVerifier.verify(before,T034Observation.observe(control,selectedPage:0,safePoint:{}),
                page:0,selected:0,expected:expected,removing:false)
            for (name,loss) in [("page2-loss",T034Fixture.pdf(moved:true,lossPage2:true)),
                                ("occurrence-loss",T034Fixture.pdf(moved:true,lossOtherOccurrence:true))] {
                try loss.write(to:f.root.appendingPathComponent(name+".pdf"),options:.withoutOverwriting)
                XCTAssertThrowsError(try ImageEditingVerifier.verify(before,T034Observation.observe(loss,selectedPage:0,safePoint:{}),
                    page:0,selected:0,expected:expected,removing:false))
            }
        }
    }

    func testJPEGExtractionRetainsEncodedFormatAndExactPayloadBytes() async throws {
        let resource = try T034Fixture.resource(format:.jpeg)
        let f = try await T034Files.make(rotated:false,bytes:T034Fixture.pdf(jpeg:resource.bytes)),client = DocumentWorkerClient()
        do {
            let hit = try await f.hit(client,x:30,y:40)
            let reply = try await f.execute(client,.extractImage(token:hit.token),destination:UUID())
            XCTAssertNil(reply.error); XCTAssertEqual(reply.imageExtraction?.format,.jpeg)
            let output = try await f.read(f.stage); XCTAssertEqual(output,resource.bytes)
            let source = try await f.read(f.source); XCTAssertEqual(source,f.bytes)
            client.close(); try await f.close()
        } catch { client.close();try? await f.close();throw error }
    }

    func testTypeDimensionMismatchAndClosedResourceAdmission() async throws {
        try await withImageFiles { f,client in
            let actual = try T034Fixture.resource()
            let mismatch = try SelectedImageResource(resourceID:actual.resourceID,bytes:actual.bytes,format:.png,pixelWidth:3,pixelHeight:2)
            let reply = try await f.execute(client,.addImage(pageID:f.pages[0],bounds:T034Fixture.quad(140,30),resourceID:mismatch.resourceID),resources:[mismatch])
            XCTAssertEqual(reply.error?.code,.unsupportedContent);try await f.refused(reply)
        }
        let valid = try T034Fixture.resource()
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(valid)) as? [String:Any])
        object["path"] = "/never-opened"
        XCTAssertThrowsError(try JSONDecoder().decode(SelectedImageResource.self,from:JSONSerialization.data(withJSONObject:object)))
        XCTAssertThrowsError(try SelectedImageResource(resourceID:UUID(),bytes:Data(repeating:0,count:SelectedImageResource.maximumBytes+1),format:.png,pixelWidth:2,pixelHeight:2))
        XCTAssertThrowsError(try SelectedImageResource(resourceID:UUID(),bytes:Data([1]),format:.png,pixelWidth:Int.max,pixelHeight:2))
    }

    func testActualDescriptorBytesMustMatchCurrentSourceHash() async throws {
        try await withImageFiles { f,client in
            let token = try await f.hit(client,x:30,y:40).token
            let original = try f.request(.removeElement(token:token)), t = original.transport, s = t.sources[0]
            let hash = String(repeating:"0",count:64)
            let forged = WorkerSourceDescriptor(operationID:s.operationID,sessionID:s.sessionID,
                revision:RevisionBinding(revisionID:s.revision.revisionID,contentHash:hash),
                identity:SourceIdentity(resourceIdentifier:s.identity.resourceIdentifier,contentHash:hash),byteCount:s.byteCount)
            let wire = FoundationStageRequest(transport:WorkerTransportRequest(schemaVersion:1,operation:t.operation,sources:[forged],stage:t.stage),
                manifest:original.manifest,phase:.imageEdit)
            let reply = try await client.execute(wire,credential:nil,sources:[f.source],stages:[f.stage])
            XCTAssertEqual(reply.error?.code,.sourceChanged); try await f.refused(reply)
        }
    }

    func testIntrinsicCropMapsThroughFiniteShearWithoutTouchingOtherOccurrence() async throws {
        var input = T034Fixture.pdf()
        let original = Data("40 0 0 20 20 30".utf8), sheared = Data("40 0 8 20 20 30".utf8)
        input.replaceSubrange(try XCTUnwrap(input.range(of:original)),with:sheared)
        let f = try await T034Files.make(rotated:false,bytes:input),client = DocumentWorkerClient()
        do {
            let hit = try await f.hit(client,x:30,y:40)
            let reply = try await f.execute(client,.cropImage(token:hit.token,crop:PDFRect(x:0.5,y:0,width:0.5,height:1)))
            let output = try await f.success(reply)
            let observed = try T034Observation.observe(output,selectedPage:0,safePoint:{})
            XCTAssertTrue(observed.images[0].matrix.near(try T034Matrix([40,0,8,20,20,30])))
            XCTAssertEqual(observed.images[0].crop,PDFRect(x:0.5,y:0,width:0.5,height:1))
            XCTAssertGreaterThan(try T034Fixture.pixel(output,x:30,y:40).green,240)
            XCTAssertGreaterThan(try T034Fixture.pixel(output,x:55,y:40).red,240)
            try T034Fixture.assertCanaries(source:input,candidate:output)
            client.close();try await f.close()
        } catch { client.close();try? await f.close();throw error }
    }

    func testT034SelectedContentsPrivateKeysRefuseSingleAndEveryArrayMember() async throws {
        for profile in ["ordinary", "array", "private-single", "private-first", "private-last"] {
            let f = try await T034Files.make(rotated: false, bytes: T034Fixture.pdf(contentsProfile: profile))
            let client = DocumentWorkerClient()
            do {
                let selected = try await f.hit(client, x: 30, y: 40)
                let reply = try await f.execute(client, .moveImage(token: selected.token, bounds: T034Fixture.quad(20, 90)))
                if profile.hasPrefix("private") {
                    XCTAssertEqual(reply.error?.code, .unsupportedContent); try await f.refused(reply)
                } else {
                    let output = try await f.success(reply)
                    XCTAssertGreaterThan(try T034Fixture.pixel(output, x: 30, y: 100).red, 240)
                    try T034Fixture.assertCanaries(source: f.bytes, candidate: output)
                }
                client.close(); try await f.close()
            } catch { client.close(); try? await f.close(); throw error }
        }
    }

    func testT034RawUntouchedXObjectAdditionCannotBeErasedByConservation() async throws {
        try await withImageFiles { f, client in
            let selected = try await f.hit(client, x: 30, y: 40)
            let positive = try await f.execute(client, .moveImage(token: selected.token, bounds: T034Fixture.quad(20, 90)))
            let output = try await f.success(positive)
            try T034Fixture.assertCanaries(source: f.bytes, candidate: output)
        }
        try await withImageFiles { f, client in
            let selected = try await f.hit(client, x: 30, y: 40)
            client.armFoundationForQualification(try XCTUnwrap(FoundationQualificationMode(rawValue: "t034RawXObjectAddition")))
            let reply = try await f.execute(client, .moveImage(token: selected.token, bounds: T034Fixture.quad(20, 90)))
            XCTAssertTrue(client.foundationDrained); XCTAssertEqual(reply.error?.code, .fidelityRequiresReview)
            try await f.refused(reply)
        }
    }

    func testT034SRGBJPEGAddAndReplaceMatchIndependentColorManagedSavedRender() async throws {
        let resource = try T034Fixture.profiledJPEG(CGColorSpace.sRGB)
        let expected = try managedJPEGPixel(resource.bytes)
        for replace in [false, true] {
            try await withImageFiles { f, client in
                let command: EditingCommand
                if replace { command = .replaceImage(token: try await f.hit(client, x: 30, y: 40).token, resourceID: resource.resourceID) }
                else { command = .addImage(pageID: f.pages[0], bounds: T034Fixture.quad(140, 30), resourceID: resource.resourceID) }
                let reply = try await f.execute(client, command, resources: [resource])
                let output = try await f.success(reply)
                let pixel = try T034Fixture.pixel(output, x: replace ? 40 : 160, y: 40,
                    colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
                for (a, b) in zip([pixel.red, pixel.green, pixel.blue], expected) { XCTAssertEqual(Double(a), Double(b), accuracy: 12) }
                try T034Fixture.assertCanaries(source: f.bytes, candidate: output)
            }
        }
    }

    func testT034DisplayP3JPEGAddAndReplaceRefuseWithoutStage() async throws {
        let resource = try T034Fixture.profiledJPEG(CGColorSpace.displayP3)
        let managed = try managedJPEGPixel(resource.bytes)
        let retagged = try managedJPEGPixel(resource.bytes, discardProfile: true)
        XCTAssertGreaterThan(zip(managed, retagged).map { abs($0 - $1) }.max() ?? 0, 8,
            "P3 fixture must distinguish genuine color management from DeviceRGB reinterpretation")
        for replace in [false, true] {
            try await withImageFiles { f, client in
                let command: EditingCommand
                if replace { command = .replaceImage(token: try await f.hit(client, x: 30, y: 40).token, resourceID: resource.resourceID) }
                else { command = .addImage(pageID: f.pages[0], bounds: T034Fixture.quad(140, 30), resourceID: resource.resourceID) }
                let reply = try await f.execute(client, command, resources: [resource])
                XCTAssertEqual(reply.error?.code, .unsupportedContent); XCTAssertTrue(client.foundationDrained)
                try await f.refused(reply)
            }
        }
    }

    private func managedJPEGPixel(_ bytes: Data, discardProfile: Bool = false) throws -> [Int] {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(bytes as CFData, nil))
        let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let image = discardProfile ? try XCTUnwrap(decoded.copy(colorSpace: space)) : decoded
        let context = try XCTUnwrap(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 16, height: 16))
        let data = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        return (0..<3).map { Int(data[(8 * 16 + 8) * 4 + $0]) }
    }

    private func refuses(_ code: OperationErrorCode, _ f: T034Files,
                         _ operation: () async throws -> FoundationStageReply) async throws {
        // Local admission is a security refusal, not evidence of native entry.
        // Retain source/empty-stage checks on both actual error paths.
        do {
            let reply = try await operation()
            XCTAssertEqual(reply.error?.code, code); XCTAssertNil(reply.stage)
        } catch let failure as OperationError {
            XCTAssertEqual(failure.code, code)
        } catch {
            let stage = try await f.read(f.stage), source = try await f.read(f.source)
            XCTAssertTrue(stage.isEmpty); XCTAssertEqual(source, f.bytes)
            throw error
        }
        let stage = try await f.read(f.stage), source = try await f.read(f.source)
        XCTAssertTrue(stage.isEmpty); XCTAssertEqual(source, f.bytes)
    }

    private func withImageFiles(rotated: Bool = false, _ body: (T034Files, DocumentWorkerClient) async throws -> Void) async throws {
        let f = try await T034Files.make(rotated: rotated), client = DocumentWorkerClient()
        do { try await body(f, client); client.close(); try await f.close() }
        catch { client.close(); try? await f.close(); throw error }
    }
}

private nonisolated struct T034Diagnostics: OutputPublicationDiagnosticSink { func emit(_ value:RedactedDiagnostic) async {} }
