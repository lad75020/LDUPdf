import AppKit
import CryptoKit
import Darwin
import Security
import SwiftUI
import XCTest
@testable import LDUPdf

/// T030 Open-to-readable benchmark using the signed service and T028's attached
/// native-window/canvas pattern; reports actual hardware and isolation evidence.
/// Scope sanity check: ordinary selected Open; no save, replacement or recovery
/// infrastructure. This benchmark does not certify panels, VoiceOver or release.
@MainActor final class ReaderPerformanceTests: XCTestCase {
    func test100RepresentativePDFsOpenToFirstActualNativePaint() async throws {
        let corpus = try await T030Corpus.load()
        let environment = await T030Environment.read(appURL: Bundle.main.bundleURL,
            appearance: NSApp.effectiveAppearance.name.rawValue,
            screenScale: NSScreen.main.map { Double($0.backingScaleFactor) })
        // The only bounded control selects a manifest-order prefix. A partial
        // run deliberately fails the full 100-file acceptance assertion.
        let suppliedLimit = ProcessInfo.processInfo.environment["LDUPDF_T030_LIMIT"]
        let parsedLimit = suppliedLimit.flatMap { Int($0) }
        let limit = parsedLimit ?? 100
        let validLimit = suppliedLimit == nil || (parsedLimit.map { (1...100).contains($0) } == true)
        var globalFailures = environment.failures
        if !validLimit { globalFailures.append("LDUPDF_T030_LIMIT must be an integer in 1...100") }
        var samples = corpus.fixtures.map { T030Sample(fixture: $0) }
        var stopped: String? = validLimit ? nil : "invalid harness control"

        // Reuse the existing off-main owned-fixture/cleanup helper. Its synthetic
        // setup is outside the timed interval; corpus originals are never copied
        // into these fixtures or rewritten. One store/service/client is used.
        // Preserve the production retained-result limit too: report resourceLimit
        // honestly rather than resetting the service to hide history exhaustion.
        var files: ReaderOwnedFixtures?
        var reader: ReaderDocumentService?
        let client = DocumentWorkerClient()
        var store: SessionStore?
        var serviceFinished = false
        var safeToRemoveOwnedFiles = true
        do {
            let owned = try await ReaderOwnedFixtures.make()
            files = owned
            let root = owned.url("t030-reader-store")
            let canonical = SessionStore(rootURL: root)
            store = canonical
            reader = try ReaderDocumentService(store: canonical, workspaceURL: root, client: client)
        } catch {
            let failure = "setup failed: \(T030Sample.describe(error))"
            stopped = failure
            globalFailures.append(failure)
        }

        for index in samples.indices {
            let fixture = corpus.fixtures[index]
            // Hashes and all manifest/filesystem work execute via @concurrent,
            // outside the clock. These reads warm the OS file cache; no claim of
            // cold-cache performance or worker prewarming is made.
            do {
                let read = try await T030Corpus.hash(fixture.url)
                samples[index].beforeSHA256 = read.sha256
                samples[index].hashReadsOnMainThread.append(read.onMainThread)
                if read.sha256 != fixture.sha256 { samples[index].failures.append("source differs from manifest before Open") }
            } catch { samples[index].failures.append("before hash failed: \(T030Sample.describe(error))") }

            if index >= limit {
                samples[index].notRunReason = "bounded prefix; excluded from acceptance numerator only"
            } else if let stopped {
                samples[index].notRunReason = stopped
            } else if samples[index].failures.isEmpty, let reader, let store {
                let attempt = T030PaintAttempt(fixture: fixture, reader: reader)
                let terminal = XCTestExpectation(description: "actual first readable paint or failure: \(fixture.id)")
                let load = Task { @MainActor in await attempt.openAndAttach(terminal: terminal) }
                let wait = await XCTWaiter.fulfillment(of: [terminal], timeout: T030Sample.timeoutSeconds)
                attempt.sample.waiterResult = String(describing: wait)
                if wait != .completed {
                    attempt.expired = true
                    attempt.sample.observationAborted = true
                    attempt.sample.timedOut = wait == .timedOut
                    attempt.sample.failures.append("open-to-paint waiter: \(wait), budget \(T030Sample.timeoutSeconds)s")
                    load.cancel()
                    // Never start another input over an uncertain operation.
                    // finish() drains the real scheduler; there is no recovery,
                    // replay, replacement client or synthetic successful receipt.
                    stopped = "earlier fixture observation did not complete: \(fixture.id)"
                }
                attempt.detach()
                if attempt.sample.observationAborted {
                    do { try await reader.finish() }
                    catch {
                        safeToRemoveOwnedFiles = false
                        globalFailures.append("aborted observation drain failed; owned workspace retained: \(T030Sample.describe(error))")
                    }
                    serviceFinished = true
                }
                await load.value
                if let session = attempt.session, !attempt.sample.observationAborted {
                    do {
                        let unchanged = try await store.snapshot(sessionID: session.sessionID)
                        attempt.sample.canonicalUnchanged = unchanged == session
                        if unchanged != session { attempt.sample.failures.append("reading changed the canonical session") }
                        try await reader.close(session: session.sessionID, operationID: UUID())
                    } catch { attempt.sample.failures.append("canonical/close check failed: \(T030Sample.describe(error))") }
                }
                attempt.sample.clientDrained = client.foundationDrained
                if !client.foundationDrained {
                    attempt.sample.failures.append("signed worker client is not drained")
                    stopped = "earlier worker requires explicit recovery: \(fixture.id)"
                }
                let before = samples[index]
                samples[index] = attempt.sample
                samples[index].beforeSHA256 = before.beforeSHA256
                samples[index].hashReadsOnMainThread = before.hashReadsOnMainThread
            } else {
                samples[index].notRunReason = "source preflight failed"
            }

            // Always hash after the attempt, including Open/render errors,
            // timeout, blocked dispatch and bounded-control omissions.
            do {
                let read = try await T030Corpus.hash(fixture.url)
                samples[index].afterSHA256 = read.sha256
                samples[index].hashReadsOnMainThread.append(read.onMainThread)
                if read.sha256 != fixture.sha256 || read.sha256 != samples[index].beforeSHA256 {
                    samples[index].failures.append("source SHA256 changed or no longer matches manifest")
                }
            } catch { samples[index].failures.append("after hash failed: \(T030Sample.describe(error))") }
            if samples[index].hashReadsOnMainThread.contains(true) {
                samples[index].failures.append("benchmark source hashing ran on main thread")
            }
            // Keep completed evidence even if a later fixture crashes the host.
            // Final teardown failures are also reported in the summary.
            try attach(T030FixtureReceipt(environment: environment, manifestSHA256: corpus.manifestSHA256,
                sample: samples[index], globalFailures: globalFailures), name: "T030-\(fixture.id)")
        }

        if let reader, !serviceFinished {
            do { try await reader.finish() }
            catch {
                safeToRemoveOwnedFiles = false
                globalFailures.append("service teardown failed; owned workspace retained: \(T030Sample.describe(error))")
            }
        }
        if let files, safeToRemoveOwnedFiles {
            do { try await files.finish() }
            catch { globalFailures.append("owned fixture cleanup failed: \(T030Sample.describe(error))") }
        }
        // A not-run input remains in the fixed denominator of 100.
        let passing = samples.filter(\.withinBudget).count
        let failures = samples.flatMap { sample in sample.failures.map { "\(sample.fixture.id): \($0)" } }
        try attach(T030Summary(sampleCount: samples.count, attempted: samples.filter(\.attempted).count,
            withinThreeSeconds: passing, boundedLimit: limit, globalFailures: globalFailures,
            fixtureFailures: failures, ownedWorkspaceRetained: safeToRemoveOwnedFiles ? nil : files?.root.path,
            qualifiesSC001: samples.allSatisfy(\.attempted) && passing >= 95 && globalFailures.isEmpty && failures.isEmpty),
            name: "T030-summary")
        XCTAssertEqual(samples.filter(\.attempted).count, 100, "A bounded, blocked or incomplete run cannot qualify SC-001")
        XCTAssertGreaterThanOrEqual(passing, 95, "SC-001 requires >=95/100 actual native first paints in <=3s; see fixture JSON")
        XCTAssertTrue(globalFailures.isEmpty, globalFailures.joined(separator: "; "))
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "; "))
    }

    private func attach<T: Encodable>(_ value: T, name: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let attachment = XCTAttachment(data: try encoder.encode(value), uniformTypeIdentifier: "public.json")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

/// Owns one native display lifetime. No PDF SDK constructor, offscreen bitmap,
/// manual record(.firstReadable), or call to didDraw can satisfy this endpoint.
@MainActor private final class T030PaintAttempt {
    let fixture: T030Fixture
    let reader: ReaderDocumentService
    var sample: T030Sample
    var session: DocumentSession?
    var expired = false
    private var state: ReaderDocumentState?
    private var window: NSWindow?
    private var began: ContinuousClock.Instant?
    private var terminal: XCTestExpectation?
    private var signalled = false

    init(fixture: T030Fixture, reader: ReaderDocumentService) {
        self.fixture = fixture; self.reader = reader; sample = T030Sample(fixture: fixture)
    }

    func openAndAttach(terminal: XCTestExpectation) async {
        self.terminal = terminal
        sample.attempted = true
        let selection = FileAccessSelection(id: UUID(), selectedURL: fixture.url, role: .sourceRead)
        do {
            began = ContinuousClock.now
            let opened = try await reader.open(selection)
            session = opened
            try Task.checkCancellation()
            guard !expired else { return }
            sample.openSeconds = elapsed()
            sample.actualPageCount = opened.pageIDs.count
            guard opened.pageIDs.count == fixture.pageCount else { throw T030Failure.invalid("actual page count differs from manifest") }
            let document = ReaderDocumentState(snapshot: opened, service: reader)
            state = document
            await document.loadPresentation()
            try Task.checkCancellation()
            guard !expired else { return }
            guard document.loadState == .rendering, let payload = document.displayPayload,
                  document.canRead, payload.readOnlyData.isEmpty, payload.contentHash == fixture.sha256 else {
                throw T030Failure.invalid("ReaderDocumentState failed to admit the exact ordinary raster-only revision: \(document.status)")
            }
            sample.presentationSeconds = elapsed()
            sample.viewState = document.model.viewState
            // Same bridge/callback routing as ReaderView, with the T028 attached
            // native window pattern. Time includes SwiftUI installation/layout
            // and the bridge's real deferred measurement delivery latency.
            let surface = PDFSnapshotView(snapshot: payload, viewState: document.model.viewState,
                selectedPageID: document.selectedPageID, selectedMatch: document.selectedMatch,
                renderPage: { try await document.renderPage($0) },
                onPage: { document.observedPage($0) },
                onMeasurement: { [weak self] in self?.measured($0, payload: payload) },
                onError: { [weak self] error in
                    guard let self, !self.expired else { return }
                    document.displayFailed(error, session: payload.sessionID, revision: payload.revisionID)
                    self.sample.failures.append("native rendering failed: \(T030Sample.describe(error))")
                    self.signal()
                })
            let host = NSHostingView(rootView: surface)
            let native = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                styleMask: [.titled], backing: .buffered, defer: false)
            native.isReleasedWhenClosed = false
            window = native
            native.contentView = host
            native.orderFront(nil)
            host.layoutSubtreeIfNeeded()
            sample.backingScale = Double(native.backingScaleFactor)
            host.displayIfNeeded()
        } catch {
            if !expired { sample.failures.append("Open/presentation failed: \(T030Sample.describe(error))"); signal() }
        }
    }

    private func measured(_ measurement: ReaderPresentationMeasurement, payload: ReaderPresentationSnapshot) {
        let observed = ContinuousClock.now
        guard !expired, !signalled, let began, let state else { return }
        sample.measurements.append(T030Measurement(measurement, openToCallback: began.duration(to: observed)))
        // Only forward the real native callback to the actual presentation state.
        state.record(measurement, session: payload.sessionID, revision: payload.revisionID)
        if measurement.phase == .firstReadable, sample.firstReadableSeconds == nil {
            let duration = began.duration(to: observed)
            sample.firstReadableSeconds = T030Sample.seconds(duration)
            sample.paintWithinThreeSeconds = duration >= .zero && duration <= .seconds(3)
            sample.visibleWindowAtPaint = window?.isVisible == true
            let canvas = (window?.contentView).flatMap { Self.canvas(in: $0) }
            sample.attachedCanvasAtPaint = canvas != nil && canvas?.window === window
                && canvas?.snapshot?.sessionID == payload.sessionID && canvas?.snapshot?.revisionID == payload.revisionID
                && canvas?.snapshot?.contentHash == payload.contentHash
            sample.cachedRasterBytesAtPaint = canvas?.cachedRasterByteCount
            sample.canvasSizePointsAtPaint = canvas.map { [Double($0.bounds.width), Double($0.bounds.height)] }
            if !sample.visibleWindowAtPaint || !sample.attachedCanvasAtPaint || (sample.cachedRasterBytesAtPaint ?? 0) == 0 {
                sample.failures.append("firstReadable lacks the exact attached visible native canvas with actual raster storage")
            }
        }
        // The bridge defers callbacks into separate MainActor tasks. Preserve
        // the firstReadable timestamp above, but allow earlier phase callbacks
        // to arrive before judging isolation; missing evidence still times out.
        let phases = Set(sample.measurements.map(\.phase))
        guard sample.firstReadableSeconds != nil,
              [ReaderPresentationPhase.privateReadHash, .decode, .pageDraw, .firstReadable]
                .allSatisfy({ phases.contains($0.rawValue) }) else { return }
        if state.loadState != .readable { sample.failures.append("actual ReaderDocumentState did not become readable") }
        for phase in [ReaderPresentationPhase.privateReadHash, .decode] {
            let events = sample.measurements.filter { $0.phase == phase.rawValue }
            if events.isEmpty || events.contains(where: { $0.onMainActor || $0.onMainThread }) {
                sample.failures.append("missing or main-actor/thread \(phase.rawValue) evidence")
            }
            if phase == .decode && !events.contains(where: { $0.durationSeconds > 0 }) {
                sample.failures.append("native decoder has no positive measured duration")
            }
        }
        for phase in [ReaderPresentationPhase.pageDraw, .firstReadable] {
            let events = sample.measurements.filter { $0.phase == phase.rawValue }
            if events.isEmpty || events.contains(where: { !$0.onMainActor || !$0.onMainThread }) {
                sample.failures.append("missing or incorrectly isolated native \(phase.rawValue) evidence")
            }
        }
        signal()
    }

    private func signal() {
        guard !signalled else { return }
        signalled = true; terminal?.fulfill()
    }
    private func elapsed() -> Double? { began.map { T030Sample.seconds($0.duration(to: .now)) } }
    private static func canvas(in view: NSView) -> ReaderTileScrollView? {
        if let canvas = view as? ReaderTileScrollView { return canvas }
        return view.subviews.lazy.compactMap { canvas(in: $0) }.first
    }
    func detach() {
        sample.observationEndSeconds = elapsed()
        if let content = window?.contentView { Self.canvas(in: content)?.dismantle() }
        state?.cancelPresentation()
        window?.orderOut(nil); window?.contentView = nil; window = nil
    }
}

private nonisolated struct T030Fixture: Encodable, Sendable {
    let id: String
    let path: String
    let pageCount: Int
    let sha256: String
    let url: URL
}

private nonisolated enum T030Failure: Error {
    case invalid(String)
}

private nonisolated struct T030Corpus: Sendable {
    let fixtures: [T030Fixture]
    let manifestSHA256: String
    private nonisolated struct Manifest: Decodable {
        let schemaVersion: Int
        let fixtures: [Entry]
    }
    private nonisolated struct Entry: Decodable {
        let id: String
        let category: String
        let expectedOutcome: String
        let path: String
        let pageCount: Int?
        let sha256: String
    }
    nonisolated struct HashRead: Sendable { let sha256: String; let onMainThread: Bool }

    @concurrent static func load() async throws -> Self {
        guard pthread_main_np() == 0 else { throw T030Failure.invalid("manifest work on main thread") }
        var repository = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { repository.deleteLastPathComponent() }
        let root = repository.appendingPathComponent("Tests/Corpus", isDirectory: true).resolvingSymlinksInPath()
        let data = try Data(contentsOf: root.appendingPathComponent("manifest.json"))
        let manifest = try JSONDecoder().decode(Manifest.self, from: data)
        let entries = manifest.fixtures.filter { $0.category == "representative" }
        guard manifest.schemaVersion == 1, entries.count == 100,
              Set(entries.map(\.id)).count == 100, Set(entries.map(\.path)).count == 100 else {
            throw T030Failure.invalid("manifest must contain exactly 100 distinct representative fixtures")
        }
        let fixtures = try entries.map { entry in
            let url = root.appendingPathComponent(entry.path).resolvingSymlinksInPath()
            guard let pageCount = entry.pageCount, (1...100).contains(pageCount), entry.expectedOutcome == "opens",
                  entry.path.hasPrefix("representative/"), !entry.path.split(separator: "/").contains(".."),
                  url.path.hasPrefix(root.path + "/representative/"), url.pathExtension.lowercased() == "pdf",
                  entry.sha256.utf8.count == 64, entry.sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                throw T030Failure.invalid("invalid representative manifest entry: \(entry.id)")
            }
            return T030Fixture(id: entry.id, path: entry.path, pageCount: pageCount, sha256: entry.sha256, url: url)
        }
        guard Set(fixtures.map(\.url)).count == 100 else {
            throw T030Failure.invalid("representative paths must resolve to 100 distinct PDF URLs")
        }
        return Self(fixtures: fixtures, manifestSHA256: digest(data))
    }

    @concurrent static func hash(_ url: URL) async throws -> HashRead {
        let onMainThread = pthread_main_np() != 0
        guard !onMainThread else { throw T030Failure.invalid("source hash on main thread") }
        let handle = try FileHandle(forReadingFrom: url)
        var hasher = SHA256()
        do {
            while let bytes = try handle.read(upToCount: 1_048_576), !bytes.isEmpty { hasher.update(data: bytes) }
        } catch { try? handle.close(); throw error }
        try handle.close()
        return HashRead(sha256: hasher.finalize().map { String(format: "%02x", $0) }.joined(), onMainThread: onMainThread)
    }
    static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}

private nonisolated struct T030Measurement: Encodable, Sendable {
    let phase: String
    let durationSeconds: Double
    let openToCallbackSeconds: Double
    let onMainActor: Bool
    let onMainThread: Bool
    init(_ value: ReaderPresentationMeasurement, openToCallback: Duration) {
        phase = value.phase.rawValue; durationSeconds = T030Sample.seconds(value.duration)
        openToCallbackSeconds = T030Sample.seconds(openToCallback)
        onMainActor = value.onMainActor; onMainThread = value.onMainThread
    }
}

private nonisolated struct T030Sample: Encodable, Sendable {
    static let timeoutSeconds: Double = 20
    let fixture: T030Fixture
    var attempted = false
    var notRunReason: String?
    var timedOut = false
    var observationAborted = false
    var waiterResult: String?
    var beforeSHA256: String?
    var afterSHA256: String?
    var hashReadsOnMainThread: [Bool] = []
    var actualPageCount: Int?
    var openSeconds: Double?
    var presentationSeconds: Double?
    var firstReadableSeconds: Double?
    var observationEndSeconds: Double?
    var paintWithinThreeSeconds = false
    var backingScale: Double?
    var viewState: ReaderViewState?
    var visibleWindowAtPaint = false
    var attachedCanvasAtPaint = false
    var cachedRasterBytesAtPaint: Int?
    var canvasSizePointsAtPaint: [Double]?
    var canonicalUnchanged = false
    var clientDrained = false
    var measurements: [T030Measurement] = []
    var failures: [String] = []
    var withinBudget: Bool {
        attempted && !observationAborted && !timedOut && failures.isEmpty && beforeSHA256 == fixture.sha256 && afterSHA256 == fixture.sha256
            && canonicalUnchanged && clientDrained && paintWithinThreeSeconds
    }
    static func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
    static func describe(_ error: any Error) -> String {
        if let error = error as? OperationError { return "OperationError.\(error.code)" }
        return String(describing: error)
    }
}

private nonisolated struct T030FixtureReceipt: Encodable {
    let schemaVersion = 1
    let environment: T030Environment
    let manifestSHA256: String
    let sample: T030Sample
    let globalFailures: [String]
    var qualifiesForNumerator: Bool { globalFailures.isEmpty && sample.withinBudget }
    enum CodingKeys: String, CodingKey { case schemaVersion, environment, manifestSHA256, sample, globalFailures, qualifiesForNumerator }
    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion, forKey: .schemaVersion); try c.encode(environment, forKey: .environment)
        try c.encode(manifestSHA256, forKey: .manifestSHA256); try c.encode(sample, forKey: .sample)
        try c.encode(globalFailures, forKey: .globalFailures); try c.encode(qualifiesForNumerator, forKey: .qualifiesForNumerator)
    }
}

private nonisolated struct T030Summary: Encodable {
    let sampleCount: Int
    let attempted: Int
    let withinThreeSeconds: Int
    let boundedLimit: Int
    let globalFailures: [String]
    let fixtureFailures: [String]
    let ownedWorkspaceRetained: String?
    let qualifiesSC001: Bool
    let denominator = 100
    let requiredWithinThreeSeconds = 95
    let thresholdSeconds = 3
}

private nonisolated struct T030Environment: Encodable, Sendable {
    let hardwareModel: String
    let cpu: String
    let architecture: String
    let operatingSystem: String
    let processorCount: Int
    let physicalMemoryBytes: UInt64
    let thermalState: Int
    let lowPowerMode: Bool
    let buildConfiguration: String
    let appearance: String
    let mainScreenBackingScale: Double?
    let hostSignature: Signature?
    let workerSignature: Signature?
    let failures: [String]
    let clock = "ContinuousClock; immediately before signed service.open to real PDFSnapshotView firstReadable callback"
    let execution = "100 manifest-order inputs, sequential, one store/service/client; no retries or prewarm"
    let cachePolicy = "Source SHA256 before Open warms filesystem cache; no cache purge; worker coldness not controlled"
    let canvasSizePoints = [800, 600]
    let filesystemIsolation = "Manifest and SHA256 via @concurrent; native parsing/hash flags taken from real callbacks"
    let scope = "Native attached canvas benchmark only; panel/TCC, keyboard/VoiceOver, minimum-hardware and release qualification are separate"

    nonisolated struct Signature: Encodable, Sendable {
        let identifier: String
        let team: String
        let flags: UInt32
        let sandboxed: Bool
        let hardenedRuntime: Bool
        let cdHash: String?
    }

    @concurrent static func read(appURL: URL, appearance: String, screenScale: Double?) async -> Self {
        var failures: [String] = []
        var host: Signature?, worker: Signature?
        do { host = try signature(appURL) }
        catch { failures.append("executing host signature: \(T030Sample.describe(error))") }
        do { worker = try signature(appURL.appendingPathComponent("Contents/XPCServices/LDUPdfDocumentWorker.xpc")) }
        catch { failures.append("embedded worker signature: \(T030Sample.describe(error))") }
        if let host, host.sandboxed || !host.hardenedRuntime { failures.append("executing host must be unsandboxed with Hardened Runtime") }
        if let worker, !worker.sandboxed || !worker.hardenedRuntime || worker.identifier != "com.lad75020.LDUPdfDocumentWorker"
            || worker.team != "RJYVGK9S3F" { failures.append("embedded signed worker does not meet production sandbox/identity/runtime boundary") }
        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "non-arm64"
        failures.append("supported native arm64 hardware is required")
        #endif
        #if DEBUG
        let build = "DEBUG (XCTest host)"
        #else
        let build = "non-DEBUG (XCTest host)"
        #endif
        let process = ProcessInfo.processInfo
        if process.operatingSystemVersion.majorVersion < 27 { failures.append("macOS 27+ required") }
        if pthread_main_np() != 0 { failures.append("environment/signature filesystem work ran on main thread") }
        return Self(hardwareModel: sysctlString("hw.model"), cpu: sysctlString("machdep.cpu.brand_string"),
            architecture: architecture, operatingSystem: process.operatingSystemVersionString,
            processorCount: process.processorCount, physicalMemoryBytes: process.physicalMemory,
            thermalState: process.thermalState.rawValue, lowPowerMode: process.isLowPowerModeEnabled,
            buildConfiguration: build, appearance: appearance, mainScreenBackingScale: screenScale,
            hostSignature: host, workerSignature: worker, failures: failures)
    }

    private static func sysctlString(_ key: String) -> String {
        var count = 0
        guard sysctlbyname(key, nil, &count, nil, 0) == 0, count > 0 else { return "unavailable" }
        var bytes = [CChar](repeating: 0, count: count)
        guard sysctlbyname(key, &bytes, &count, nil, 0) == 0 else { return "unavailable" }
        return String(decoding: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    // Same strict Security.framework checks as T022's normal-product helper,
    // applied to the actual executing host/embedded worker, not a frozen app.
    private static func signature(_ url: URL) throws -> Signature {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, SecCSFlags(rawValue: 0), &code) == errSecSuccess,
              let code else { throw T030Failure.invalid("cannot load static code") }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString("anchor apple generic" as CFString, SecCSFlags(rawValue: 0), &requirement) == errSecSuccess,
              let requirement,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures), requirement) == errSecSuccess else {
            throw T030Failure.invalid("strict signature validation failed")
        }
        var dictionary: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &dictionary) == errSecSuccess,
              let info = dictionary as? [String: Any], let identifier = info[kSecCodeInfoIdentifier as String] as? String,
              let team = info[kSecCodeInfoTeamIdentifier as String] as? String,
              let flags = info[kSecCodeInfoFlags as String] as? NSNumber else { throw T030Failure.invalid("missing signing information") }
        let entitlements = info[kSecCodeInfoEntitlementsDict as String] as? [String: Any] ?? [:]
        return Signature(identifier: identifier, team: team, flags: flags.uint32Value,
            sandboxed: entitlements["com.apple.security.app-sandbox"] as? Bool == true,
            hardenedRuntime: flags.uint32Value & 0x10000 != 0,
            cdHash: (info[kSecCodeInfoUnique as String] as? Data)?.map { String(format: "%02x", $0) }.joined())
    }
}
