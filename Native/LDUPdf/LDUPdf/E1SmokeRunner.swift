#if DEBUG
import Foundation

/// Runtime-visible debug entry avoids LLDB Swift-module cache/internal-type lookup ambiguity.
@objc(LDUPdfE1SmokeEntry) nonisolated final class E1SmokeEntry: NSObject {
    @objc static func start() {
        Task { @MainActor in print(await E1SmokeRunner.run()) }
    }
}

/// Explicit debugger-invoked, non-XCTest execution of the E1 synthetic qualification profile.
/// Does not run on ordinary launch and is not compiled into Release.
@MainActor enum E1SmokeRunner {
    private static func require(_ condition: Bool) throws { if !condition { throw E1Error.verificationFailed } }
    private static func expectFailure(_ client: E1QualificationClient, input: Data, expected: E1Error) async throws {
        let id = UUID().uuidString; try await client.prepare(id)
        do { _ = try await client.run(input, id: id); throw E1Error.invalidReply }
        catch { try require(error as? E1Error == expected) }
    }
    static func run() async -> String {
        var client = E1QualificationClient()
        defer { client.close() }
        var checks = [String: Bool]()
        do {
            let source = E1SyntheticPDF.make()
            var produced: E1Result?
            for _ in 0..<3 {
                let id = UUID().uuidString; try await client.prepare(id)
                let result = try await client.run(source, id: id)
                guard let metadata = try JSONSerialization.jsonObject(with: result.report) as? [String: Any] else { throw E1Error.invalidReply }
                try require(metadata["maxActiveNativeCalls"] as? Int == 1 && metadata["lifecycleBalanced"] as? Bool == true && metadata["zipRoundTrip"] as? Bool == true)
                produced = result
            }
            checks["publicCRepeatLifetimesAndZIP"] = true
            try await expectFailure(client, input: Data("not a PDF".utf8), expected: .invalidPDF)
            checks["malformed"] = true
            try await expectFailure(client, input: Data(repeating: 0, count: 16 * 1024 * 1024 + 1), expected: .resourceLimit)
            checks["sizeLimit"] = true
            let netErrno = try await client.networkErrno()
            try require(netErrno == EPERM || netErrno == EACCES)
            checks["sandboxNetworkDenied"] = true
            let cancelled = UUID().uuidString; try await client.prepare(cancelled)
            let accepted = try await client.cancel(cancelled); try require(accepted)
            do { _ = try await client.run(source, id: cancelled); throw E1Error.invalidReply }
            catch { try require(error as? E1Error == .cancelled) }
            checks["cancelBeforeNativeEntry"] = true
            let entered = UUID().uuidString; try await client.prepare(entered)
            let armed = try await client.armCheckpoint(entered); try require(armed)
            let activeClient = client
            async let activeResult = activeClient.run(source, id: entered)
            try await client.waitForCheckpoint(entered)
            let activeCancel = try await client.cancel(entered); try require(activeCancel)
            do { _ = try await activeResult; throw E1Error.invalidReply }
            catch { try require(error as? E1Error == .cancelled) }
            checks["cancelAfterRealNativeRender"] = true
            let originalPID = try await client.pid()
            let killed = UUID().uuidString; try await client.prepare(killed)
            let killArmed = try await client.armCheckpoint(killed); try require(killArmed)
            let killClient = client
            async let killedResult = killClient.run(source, id: killed)
            try await client.waitForCheckpoint(killed); client.terminate()
            do { _ = try await killedResult; throw E1Error.invalidReply }
            catch { try require(error as? E1Error == .workerCrashed) }
            client.close(); client = E1QualificationClient()
            let replacementPID = try await client.pid(); try require(originalPID != replacementPID)
            let recovered = UUID().uuidString; try await client.prepare(recovered)
            _ = try await client.run(source, id: recovered)
            checks["inFlightKillAndRestart"] = true
            let blocked = UUID().uuidString; try await client.prepare(blocked)
            let blockedArmed = try await client.armCheckpoint(blocked); try require(blockedArmed)
            let blockedClient = client
            async let blockedResult = blockedClient.run(source, id: blocked)
            try await client.waitForCheckpoint(blocked)
            do { _ = try await blockedResult; throw E1Error.invalidReply }
            catch { try require(error as? E1Error == .workerCrashed) }
            client.close(); client = E1QualificationClient()
            let watchdogReplacementPID = try await client.pid()
            try require(watchdogReplacementPID != replacementPID)
            checks["watchdogKillsBlockedLifecycle"] = true
            let xml = "<xdp:xdp xmlns:xdp=\"http://ns.adobe.com/xdp/\"></xdp:xdp>"
            let activeInputs: [String: Data] = [
                "XFA": E1SyntheticPDF.make(extraCatalog: "/AcroForm << /XFA 6 0 R >>", extraObjects: ["<< /Length \(xml.utf8.count) >>\nstream\n\(xml)\nendstream"]),
                "Launch": E1SyntheticPDF.make(extraCatalog: "/OpenAction << /S /Launch /F (LDUPDF_E1_MUST_NOT_LAUNCH) >>"),
                "remoteGoTo": E1SyntheticPDF.make(extraCatalog: "/OpenAction << /S /GoToR /F (http://127.0.0.1:9/e1) /D [0 /Fit] >>"),
                "pageAction": E1SyntheticPDF.make(extraPage: "/AA << /O << /S /URI /URI (http://127.0.0.1:9/e1) >> >>"),
                "annotationAction": E1SyntheticPDF.make(extraPage: "/Annots [<< /Type /Annot /Subtype /Link /Rect [0 0 20 20] /A << /S /JavaScript /JS (app.alert\\(1\\)) >> >>]"),
                "documentJavaScript": E1SyntheticPDF.make(extraCatalog: "/Names << /JavaScript << /Names [(script) << /S /JavaScript /JS (app.alert\\(1\\)) >>] >> >>")
            ]
            for (name, input) in activeInputs {
                try await expectFailure(client, input: input, expected: .unsupportedContent)
                checks["refused-" + name] = true
            }
            guard let result = produced else { throw E1Error.invalidReply }
            let receipt: [String: Any] = ["schemaVersion": 1, "status": "PASS", "boundary": "E1 prototype only; not foundation/story acceptance", "checks": checks, "networkErrno": netErrno, "workerPIDs": [originalPID, replacementPID, watchdogReplacementPID], "independentOutputVerification": "pending external consumer"]
            let receiptData = try JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys, .prettyPrinted])
            let directory = try await Task.detached {
                let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                    .appendingPathComponent("LDUPdf/E1/Resume16-" + UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
                try source.write(to: base.appendingPathComponent("input.pdf"), options: [.atomic])
                try result.pdf.write(to: base.appendingPathComponent("output.pdf"), options: [.atomic])
                try result.report.write(to: base.appendingPathComponent("native-receipt.json"), options: [.atomic])
                try receiptData.write(to: base.appendingPathComponent("runtime-receipt.json"), options: [.atomic])
                return base.path
            }.value
            // Explicitly export ONLY this runner's self-created synthetic artifacts through diagnostics.
            // This avoids widening sandbox/TCC grants to retrieve the private app container.
            for (name, bytes) in [("input.pdf", source), ("output.pdf", result.pdf), ("native-receipt.json", result.report), ("runtime-receipt.json", receiptData)] {
                print("E1_SYNTHETIC_ARTIFACT " + name + " " + bytes.base64EncodedString())
            }
            return "E1_SMOKE_PASS " + directory
        } catch {
            return "E1_SMOKE_FAIL code=" + String((error as NSError).code)
        }
    }
}
#endif
