import Foundation

/// Release document surface refuses until the versioned contracts are qualified.
/// The normal recoveryStatus(withReply:) selector is inherited from DocumentWorkerXPC.
/// Qualification controls are intentionally absent from Release builds.
@objc protocol LDUPdfDocumentWorkerProtocol: DocumentWorkerXPC {
    #if DEBUG
    func prepareQualification(_ jobID: String, withReply reply: @escaping @Sendable (String?) -> Void)
    func qualifyPDF(_ data: Data, jobID: String, withReply reply: @escaping @Sendable (Data?, Data?, String?) -> Void)
    func cancelQualification(_ jobID: String, withReply reply: @escaping @Sendable (Bool) -> Void)
    func qualificationProcessID(withReply reply: @escaping @Sendable (Int32) -> Void)
    func qualificationNetworkErrno(withReply reply: @escaping @Sendable (Int32) -> Void)
    func armQualificationCheckpoint(_ id: String, withReply reply: @escaping @Sendable (Bool) -> Void)
    func qualificationCheckpointReached(_ id: String, withReply reply: @escaping @Sendable (Bool) -> Void)
    func terminateForQualification()
    #endif
}
