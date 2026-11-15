#if DEBUG
import Foundation
import Synchronization

/// Development-only qualification selectors. No document-engine handles cross XPC.
@objc nonisolated protocol E1WorkerInterface {
    func prepareQualification(_ jobID: String, withReply reply: @escaping @Sendable (String?) -> Void)
    func qualifyPDF(_ data: Data, jobID: String, withReply reply: @escaping @Sendable (Data?, Data?, String?) -> Void)
    func cancelQualification(_ jobID: String, withReply reply: @escaping @Sendable (Bool) -> Void)
    func qualificationProcessID(withReply reply: @escaping @Sendable (Int32) -> Void)
    func qualificationNetworkErrno(withReply reply: @escaping @Sendable (Int32) -> Void)
    func armQualificationCheckpoint(_ id: String, withReply reply: @escaping @Sendable (Bool) -> Void)
    func qualificationCheckpointReached(_ id: String, withReply reply: @escaping @Sendable (Bool) -> Void)
    func terminateForQualification()
}
nonisolated enum E1Error: String, Error, Sendable { case workerCrashed, timeout, invalidReply, invalidPDF, resourceLimit, cancelled, verificationFailed, unsupportedContent }
nonisolated struct E1Result: Sendable { let pdf: Data; let report: Data }

/// The callback and deadline race is resolved once under a mutex; late replies are ignored.
nonisolated final class E1ReplyGate<T: Sendable>: Sendable {
    private let continuation: Mutex<CheckedContinuation<T, any Error>?>
    init(_ value: CheckedContinuation<T, any Error>) { continuation = Mutex(value) }
    func finish(_ result: Result<T, any Error>) {
        let owned = continuation.withLock { value in let old = value; value = nil; return old }
        owned?.resume(with: result)
    }
}

@MainActor final class E1QualificationClient {
    private let connection: NSXPCConnection
    private var activated = false, stopped = false
    init() {
        connection = NSXPCConnection(serviceName: "com.lad75020.LDUPdfDocumentWorker")
        connection.remoteObjectInterface = NSXPCInterface(with: (any E1WorkerInterface).self)
        connection.setCodeSigningRequirement("anchor apple generic and certificate leaf[subject.OU] = \"RJYVGK9S3F\" and identifier \"com.lad75020.LDUPdfDocumentWorker\"")
    }
    func close() { stopped = true; connection.invalidate() }
    private func activateIfNeeded() throws {
        guard !stopped else { throw E1Error.workerCrashed }
        if Task.isCancelled { throw E1Error.cancelled }
        if !activated { activated = true; connection.activate() }
    }
    private func rpc<T: Sendable>(_ call: (any E1WorkerInterface, E1ReplyGate<T>) -> Void) async throws -> T {
        try activateIfNeeded()
        return try await withCheckedThrowingContinuation { continuation in
            let gate = E1ReplyGate<T>(continuation)
            DispatchQueue.global().asyncAfter(deadline: .now() + 20) { gate.finish(.failure(E1Error.timeout)) }
            let onError: @Sendable (any Error) -> Void = { _ in gate.finish(.failure(E1Error.workerCrashed)) }
            guard let proxy = connection.remoteObjectProxyWithErrorHandler(onError) as? any E1WorkerInterface else {
                gate.finish(.failure(E1Error.invalidReply)); return
            }
            call(proxy, gate)
        }
    }
    func prepare(_ id: String) async throws {
        let _: Bool = try await rpc { proxy, gate in
            proxy.prepareQualification(id) { error in
                if let error { gate.finish(.failure(E1Error(rawValue: error) ?? .invalidReply)) }
                else { gate.finish(.success(true)) }
            }
        }
    }
    func run(_ pdf: Data, id: String) async throws -> E1Result {
        try await rpc { proxy, gate in
            proxy.qualifyPDF(pdf, jobID: id) { pdf, report, error in
                if let error { gate.finish(.failure(E1Error(rawValue: error) ?? .invalidReply)) }
                else if let pdf, let report { gate.finish(.success(E1Result(pdf: pdf, report: report))) }
                else { gate.finish(.failure(E1Error.invalidReply)) }
            }
        }
    }
    func cancel(_ id: String) async throws -> Bool {
        try await rpc { proxy, gate in proxy.cancelQualification(id) { gate.finish(.success($0)) } }
    }
    func pid() async throws -> Int32 {
        try await rpc { proxy, gate in proxy.qualificationProcessID { gate.finish(.success($0)) } }
    }
    func armCheckpoint(_ id: String) async throws -> Bool {
        try await rpc { proxy, gate in proxy.armQualificationCheckpoint(id) { gate.finish(.success($0)) } }
    }
    func checkpointReached(_ id: String) async throws -> Bool {
        try await rpc { proxy, gate in proxy.qualificationCheckpointReached(id) { gate.finish(.success($0)) } }
    }
    func waitForCheckpoint(_ id: String) async throws {
        for _ in 0..<40 {
            if try await checkpointReached(id) { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw E1Error.timeout
    }
    func networkErrno() async throws -> Int32 {
        try await rpc { proxy, gate in proxy.qualificationNetworkErrno { gate.finish(.success($0)) } }
    }
    func terminate() {
        (connection.remoteObjectProxy as? any E1WorkerInterface)?.terminateForQualification()
    }
}

nonisolated enum E1SyntheticPDF {
    static func make(extraCatalog: String = "", extraPage: String = "", extraObjects: [String] = []) -> Data {
        let content = "BT /F1 12 Tf 32 220 Td (LDUPDF_E1_SOURCE) Tj ET"
        let objects = ["<< /Type /Catalog /Pages 2 0 R \(extraCatalog) >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>", "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R \(extraPage) >>", "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>", "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream"] + extraObjects
        var pdf = "%PDF-1.7\n"
        var offsets = [0]
        for (index, object) in objects.enumerated() { offsets.append(pdf.utf8.count); pdf += "\(index + 1) 0 obj\n\(object)\nendobj\n" }
        let xref = pdf.utf8.count
        pdf += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets.dropFirst() { pdf += String(format: "%010d 00000 n \n", offset) }
        pdf += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(pdf.utf8)
    }
}
#endif
