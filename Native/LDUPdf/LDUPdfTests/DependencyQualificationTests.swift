#if DEBUG
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

@MainActor final class DependencyQualificationTests: XCTestCase {
    func testPublicNativeImportSaveAndRepeatedLifetimes() async throws {
        let client = E1QualificationClient(); defer { client.close() }
        for _ in 0..<3 {
            let id = "opaque-E1-" + UUID().uuidString; try await client.prepare(id)
            let source = E1SyntheticPDF.make()
            let result = try await client.run(source, id: id)
            let document = try XCTUnwrap(PDFDocument(data: result.pdf))
            XCTAssertEqual(document.pageCount, 1)
            XCTAssertTrue(document.string?.contains("LDUPDF_E1_SOURCE") == true)
            XCTAssertTrue(document.string?.contains("LDUPDF_E1_PUBLIC_API") == true)
            let report = try XCTUnwrap(JSONSerialization.jsonObject(with: result.report) as? [String: Any])
            XCTAssertEqual(report["maxActiveNativeCalls"] as? Int, 1)
            XCTAssertEqual(report["lifecycleBalanced"] as? Bool, true)
            XCTAssertEqual(report["zipRoundTrip"] as? Bool, true)
        }
    }
    func testMalformedInputFailsWithoutOutput() async throws {
        let client = E1QualificationClient(); defer { client.close() }
        let id = UUID().uuidString; try await client.prepare(id)
        do { _ = try await client.run(Data("not a PDF".utf8), id: id); XCTFail("Accepted malformed input") }
        catch { XCTAssertEqual(error as? E1Error, .invalidPDF) }
    }
    func testOversizedInputFailsWithoutOutput() async throws {
        let client = E1QualificationClient(); defer { client.close() }
        let id = UUID().uuidString; try await client.prepare(id)
        do { _ = try await client.run(Data(repeating: 0, count: 16 * 1024 * 1024 + 1), id: id); XCTFail("Accepted oversized input") }
        catch { XCTAssertEqual(error as? E1Error, .resourceLimit) }
    }
    func testCancellationBeforeNativeEntryAndSubsequentRecovery() async throws {
        let client = E1QualificationClient(); defer { client.close() }
        let id = UUID().uuidString; try await client.prepare(id)
        let cancelled = try await client.cancel(id); XCTAssertTrue(cancelled)
        do { _ = try await client.run(E1SyntheticPDF.make(), id: id); XCTFail("Cancelled job returned output") }
        catch { XCTAssertEqual(error as? E1Error, .cancelled) }
        let next = UUID().uuidString; try await client.prepare(next)
        let output = try await client.run(E1SyntheticPDF.make(), id: next)
        XCTAssertNotNil(PDFDocument(data: output.pdf))
    }
    func testWorkerNetworkIsDeniedBySandbox() async throws {
        let client = E1QualificationClient(); defer { client.close() }
        let code = try await client.networkErrno()
        XCTAssertTrue(code == EPERM || code == EACCES, "Expected sandbox denial, not merely an absent listener (errno \(code))")
    }
    func testKilledWorkerRestartsWithDifferentPID() async throws {
        let client = E1QualificationClient(); defer { client.close() }
        let original = try await client.pid(); XCTAssertGreaterThan(original, 0)
        client.terminate()
        let next = E1QualificationClient(); defer { next.close() }
        var restarted: Int32 = original
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(100))
            if let candidate = try? await next.pid(), candidate != original { restarted = candidate; break }
        }
        XCTAssertGreaterThan(restarted, 0)
        XCTAssertNotEqual(restarted, original)
        let id = UUID().uuidString; try await next.prepare(id)
        let output = try await next.run(E1SyntheticPDF.make(), id: id)
        XCTAssertNotNil(PDFDocument(data: output.pdf))
    }
    func testSecondConnectionIsBusyUntilSoleNativeJobDrains() async throws {
        let first = E1QualificationClient(); defer { first.close() }
        let second = E1QualificationClient(); defer { second.close() }
        let firstID = UUID().uuidString, secondID = UUID().uuidString
        try await first.prepare(firstID)
        let armed = try await first.armCheckpoint(firstID); XCTAssertTrue(armed)
        let work = Task { try await first.run(E1SyntheticPDF.make(), id: firstID) }
        do {
            try await first.waitForCheckpoint(firstID)
            let firstPID = try await first.pid(), secondPID = try await second.pid()
            XCTAssertEqual(firstPID, secondPID) // Actual service identity, no cloned PID.
            do { try await second.prepare(secondID); XCTFail("Second native reservation was accepted") }
            catch { XCTAssertEqual(error as? E1Error, .resourceLimit) }
            let stillHeld = try await first.checkpointReached(firstID); XCTAssertTrue(stillHeld)
            let cancelled = try await first.cancel(firstID); XCTAssertTrue(cancelled)
            do { _ = try await work.value; XCTFail("Cancelled job returned output") }
            catch { XCTAssertEqual(error as? E1Error, .cancelled) }
            // Explicitly request a different operation after actual run cleanup.
            try await second.prepare(secondID)
            let output = try await second.run(E1SyntheticPDF.make(), id: secondID)
            let report = try XCTUnwrap(JSONSerialization.jsonObject(with: output.report) as? [String: Any])
            XCTAssertEqual(report["maxActiveNativeCalls"] as? Int, 1)
            XCTAssertEqual(report["lifecycleBalanced"] as? Bool, true)
            XCTAssertNotNil(PDFDocument(data: output.pdf))
        } catch {
            _ = try? await first.cancel(firstID); _ = await work.result; throw error
        }
    }
    func testCancellationAfterRealNativeRender() async throws {
        let client = E1QualificationClient(); defer { client.close() }
        let id = UUID().uuidString; try await client.prepare(id)
        let armed = try await client.armCheckpoint(id); XCTAssertTrue(armed)
        async let result = client.run(E1SyntheticPDF.make(), id: id)
        try await client.waitForCheckpoint(id)
        let accepted = try await client.cancel(id); XCTAssertTrue(accepted)
        do { _ = try await result; XCTFail("Entered cancelled job returned output") }
        catch { XCTAssertEqual(error as? E1Error, .cancelled) }
    }
    func testKillWithOutstandingNativeOperation() async throws {
        let client = E1QualificationClient(); defer { client.close() }
        let id = UUID().uuidString; try await client.prepare(id)
        let original = try await client.pid()
        let armed = try await client.armCheckpoint(id); XCTAssertTrue(armed)
        async let result = client.run(E1SyntheticPDF.make(), id: id)
        try await client.waitForCheckpoint(id)
        client.terminate()
        do { _ = try await result; XCTFail("Killed job returned output") }
        catch { XCTAssertEqual(error as? E1Error, .workerCrashed) }
        let replacement = E1QualificationClient(); defer { replacement.close() }
        let restarted = try await replacement.pid(); XCTAssertNotEqual(original, restarted)
        let next = UUID().uuidString; try await replacement.prepare(next)
        let output = try await replacement.run(E1SyntheticPDF.make(), id: next)
        XCTAssertNotNil(PDFDocument(data: output.pdf))
    }
    func testWatchdogTerminatesBlockedNativeLifecycle() async throws {
        let client = E1QualificationClient(); defer { client.close() }
        let id = UUID().uuidString; try await client.prepare(id)
        let armed = try await client.armCheckpoint(id); XCTAssertTrue(armed)
        async let result = client.run(E1SyntheticPDF.make(), id: id)
        try await client.waitForCheckpoint(id)
        // Fault-injected native lifecycle barrier waits 30s; worker watchdog must kill it at 12s.
        do { _ = try await result; XCTFail("Watchdog job returned output") }
        catch { XCTAssertEqual(error as? E1Error, .workerCrashed) }
    }
    func testAbandonedPreparationsDoNotExhaustAdmission() async throws {
        let owner = E1QualificationClient()
        let keeper = E1QualificationClient(); defer { keeper.close() }
        let original = try await keeper.pid()
        try await owner.prepare(UUID().uuidString)
        do { try await owner.prepare(UUID().uuidString); XCTFail("Second preparation was accepted") }
        catch { XCTAssertEqual(error as? E1Error, .resourceLimit) }
        owner.close()
        let fresh = UUID().uuidString
        var admitted = false
        for _ in 0..<40 {
            do { try await keeper.prepare(fresh); admitted = true; break }
            catch E1Error.resourceLimit { try await Task.sleep(for: .milliseconds(50)) }
        }
        XCTAssertTrue(admitted)
        let same = try await keeper.pid(); XCTAssertEqual(same, original)
        if admitted { _ = try await keeper.run(E1SyntheticPDF.make(), id: fresh) }
    }
    func testXFAAndDocumentPageAnnotationActionsAreRefused() async throws {
        let client = E1QualificationClient(); defer { client.close() }
        let xml = "<xdp:xdp xmlns:xdp=\"http://ns.adobe.com/xdp/\"></xdp:xdp>"
        let inputs = [
            E1SyntheticPDF.make(extraCatalog: "/AcroForm << /XFA 6 0 R >>", extraObjects: ["<< /Length \(xml.utf8.count) >>\nstream\n\(xml)\nendstream"]),
            E1SyntheticPDF.make(extraCatalog: "/OpenAction << /S /Launch /F (LDUPDF_E1_MUST_NOT_LAUNCH) >>"),
            E1SyntheticPDF.make(extraCatalog: "/OpenAction << /S /GoToR /F (http://127.0.0.1:9/e1) /D [0 /Fit] >>"),
            E1SyntheticPDF.make(extraPage: "/AA << /O << /S /URI /URI (http://127.0.0.1:9/e1) >> >>"),
            E1SyntheticPDF.make(extraPage: "/Annots [<< /Type /Annot /Subtype /Link /Rect [0 0 20 20] /A << /S /JavaScript /JS (app.alert\\(1\\)) >> >>]")
        ]
        for input in inputs {
            let id = UUID().uuidString; try await client.prepare(id)
            do { _ = try await client.run(input, id: id); XCTFail("Active-content fixture accepted") }
            catch { XCTAssertEqual(error as? E1Error, .unsupportedContent) }
        }
    }
    func testJavaScriptDocumentRefusedWithoutExecution() async throws {
        let client = E1QualificationClient(); defer { client.close() }
        let id = UUID().uuidString; try await client.prepare(id)
        let pdf = E1SyntheticPDF.make(extraCatalog: "/Names << /JavaScript << /Names [(script) << /S /JavaScript /JS (app.alert\\(1\\)) >>] >> >>")
        do { _ = try await client.run(pdf, id: id); XCTFail("Accepted document JavaScript") }
        catch { XCTAssertEqual(error as? E1Error, .unsupportedContent) }
    }
}
#endif
