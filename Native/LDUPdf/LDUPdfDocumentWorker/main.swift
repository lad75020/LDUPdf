import Foundation

final class ServiceDelegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        // Qualification includes deliberate worker death, so only the signed host may use it.
        // This is a code-signature boundary, not a caller-supplied PID or team string.
        connection.setCodeSigningRequirement("anchor apple generic and certificate leaf[subject.OU] = \"RJYVGK9S3F\" and identifier \"com.lad75020.LDUPdf\"")
        connection.exportedInterface = NSXPCInterface(with: (any LDUPdfDocumentWorkerProtocol).self)
        if let interface = connection.exportedInterface { DocumentWorkerXPCInterfaces.configure(interface) }
        let exported = LDUPdfDocumentWorker()
        connection.exportedObject = exported
        let onInvalidation: @Sendable () -> Void = {
            exported.abandonDocumentJobs()
            #if DEBUG
            exported.abandonQualifications()
            #endif
        }
        connection.invalidationHandler = onInvalidation
        connection.activate()
        return true
    }
}
let delegate = ServiceDelegate()
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.activate()
RunLoop.current.run()
