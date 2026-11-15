import Foundation

/// Development-only adapter for independent consumers. Not an application service,
/// production RuntimeOutputVerifier, or a replacement PDF processing runtime.
/// Execute only in the unshipped LDUPdfDependencyAudit target, off any UI thread.
enum IndependentOutputVerifier {
    enum Failure: Error {
        case missingConsumer
        case invalidRoot
        case timedOut
        case consumerRejected(Int32)
    }

    static func verify(repository: URL, manifest: URL, report: URL) throws {
        let root = repository.standardizedFileURL.resolvingSymlinksInPath()
        let python = root.appendingPathComponent(".hermes/qa-tools/bin/python")
        let script = root.appendingPathComponent("Tests/Tools/verify-output.py")
        let corpus = root.appendingPathComponent("Tests/Corpus").path + "/"
        guard manifest.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(corpus),
              report.standardizedFileURL.path.hasPrefix(root.path + "/Documentation/Evidence/") else {
            throw Failure.invalidRoot
        }
        guard FileManager.default.isExecutableFile(atPath: python.path),
              FileManager.default.fileExists(atPath: script.path) else {
            throw Failure.missingConsumer
        }
        try FileManager.default.createDirectory(at: report.deletingLastPathComponent(),
                                               withIntermediateDirectories: true)
        let console = report.deletingPathExtension().appendingPathExtension("console.txt")
        guard FileManager.default.createFile(atPath: console.path, contents: nil) else {
            throw Failure.invalidRoot
        }
        let handle = try FileHandle(forWritingTo: console)
        defer { try? handle.close() }
        let process = Process()
        process.executableURL = python
        process.arguments = [script.path, "--corpus", manifest.path, "--report", report.path]
        process.currentDirectoryURL = root
        process.standardInput = FileHandle.nullDevice
        // File-backed output avoids child pipe fill deadlock on a full corpus.
        process.standardOutput = handle
        process.standardError = handle
        try process.run()
        let deadline = Date().addingTimeInterval(300)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if process.isRunning {
            process.terminate()
            throw Failure.timedOut
        }
        guard process.terminationStatus == 0 else {
            throw Failure.consumerRejected(process.terminationStatus)
        }
    }
}
