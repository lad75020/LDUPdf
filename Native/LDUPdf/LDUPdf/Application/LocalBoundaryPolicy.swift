import AppKit
import Foundation

nonisolated enum LocalBoundaryDocumentDataKind: String, CaseIterable, Sendable {
    case pdfBytes, annotations, documentName, documentPath, thumbnail, derivedText, documentMetadata
}

/// Eligibility carries no endpoint, body, headers, query, identifier or bytes.
/// This is not a network client or authorization to introduce a new service.
nonisolated enum LocalBoundaryAction: Sendable {
    case nonDocumentServiceEligibility
    case webLink(target: String)
    case javaScript
    case launch
    case automaticAttachment
    case remoteResource
    case appManagedDocumentTransmission(LocalBoundaryDocumentDataKind)
}

nonisolated enum LocalBoundaryActivation: Sendable {
    case automatic, userActivated, cancelled
}

nonisolated enum LocalBoundaryDisclosure: Sendable {
    case notShown, externalBrowserAccepted, cancelled
}

nonisolated enum LocalBoundaryOutcome: Equatable, Sendable {
    case nonDocumentServicePermitted
    /// System acceptance only; never a claim that a page loaded or was safe.
    case browserHandoffAccepted
}

@MainActor protocol LocalBoundaryBrowserOpening: AnyObject {
    /// Only an already validated, unchanged HTTP(S) target may reach this seam.
    func open(_ url: URL) async throws -> Bool
}

/// Platform adapter; consent is enforced by LocalBoundaryPolicy before dispatch.
@MainActor final class SystemBrowserHandoff: LocalBoundaryBrowserOpening {
    func open(_ url: URL) async throws -> Bool {
        try Task.checkCancellation()
        guard LocalBoundaryWebTarget.validate(url.absoluteString) != nil else {
            throw OperationError(code: .unsupportedContent)
        }
        return NSWorkspace.shared.open(url)
    }
}

@MainActor final class LocalBoundaryPolicy {
    private let browser: any LocalBoundaryBrowserOpening
    private let diagnostics: any OutputPublicationDiagnosticSink

    init(browser: any LocalBoundaryBrowserOpening,
         diagnostics: any OutputPublicationDiagnosticSink) {
        self.browser = browser
        self.diagnostics = diagnostics
    }

    /// No document object, payload, URLRequest, metadata dictionary or upload API.
    func handle(_ action: LocalBoundaryAction,
                activation: LocalBoundaryActivation,
                disclosure: LocalBoundaryDisclosure,
                operationID: UUID) async throws -> LocalBoundaryOutcome {
        do {
            guard !Task.isCancelled, activation != .cancelled, disclosure != .cancelled else {
                throw OperationError(code: .cancelled)
            }
            switch action {
            case .nonDocumentServiceEligibility:
                return .nonDocumentServicePermitted
            case .appManagedDocumentTransmission:
                throw OperationError(code: .permissionDenied)
            case .javaScript, .launch, .automaticAttachment, .remoteResource:
                throw OperationError(code: .unsupportedContent)
            case .webLink(let target):
                guard activation == .userActivated, disclosure == .externalBrowserAccepted else {
                    throw OperationError(code: .permissionDenied)
                }
                guard let url = LocalBoundaryWebTarget.validate(target) else {
                    throw OperationError(code: .unsupportedContent)
                }
                try Task.checkCancellation()
                let accepted = try await browser.open(url)
                // An external handoff already accepted by the OS cannot be retracted.
                try Task.checkCancellation()
                guard accepted else { throw OperationError(code: .providerUnavailable) }
                return .browserHandoffAccepted
            }
        } catch {
            let code: OperationErrorCode
            if error is CancellationError {
                code = .cancelled
            } else if let closed = error as? OperationError {
                code = closed.code
            } else {
                let native = error as NSError
                code = Task.isCancelled
                    || (native.domain == NSURLErrorDomain && native.code == NSURLErrorCancelled)
                    || (native.domain == NSCocoaErrorDomain && native.code == NSUserCancelledError)
                    ? .cancelled : .providerUnavailable
            }
            await diagnostics.emit(RedactedDiagnostic(operationID: operationID, code: code))
            throw OperationError(code: code)
        }
    }
}

/// Syntax admission only: cannot infer whether an original PDF URL embeds data.
/// Never repair, normalize, resolve, fetch, or append anything to the target.
private nonisolated enum LocalBoundaryWebTarget {
    static func validate(_ target: String) -> URL? {
        guard !target.isEmpty, target.utf8.count <= 8_192 else { return nil }
        let bytes = Array(target.utf8)
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            guard byte > 0x20, byte < 0x7f, byte != 0x5c else { return nil }
            if byte == 0x25 {
                guard index + 2 < bytes.count,
                      let high = hex(bytes[index + 1]), let low = hex(bytes[index + 2]) else { return nil }
                let decoded = high * 16 + low
                guard decoded >= 0x20, decoded != 0x7f, decoded != 0x5c else { return nil }
                index += 2
            }
            index += 1
        }
        guard let decoded = target.removingPercentEncoding,
              !decoded.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let components = URLComponents(string: target),
              let scheme = components.scheme,
              ["http", "https"].contains(scheme.lowercased()),
              target.hasPrefix(scheme + "://"),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              let encodedHost = components.percentEncodedHost, !encodedHost.contains("%"),
              let url = URL(string: target, encodingInvalidCharacters: false),
              url.baseURL == nil, url.absoluteString == target else { return nil }
        // Reject an empty, nonnumeric or out-of-range explicit port, rather than
        // relying on a parser/browser's default-port interpretation.
        let authority = target.dropFirst(scheme.utf8.count + 3).prefix { !"/?#".contains($0) }
        let suffix: Substring
        if authority.first == "[" {
            guard let closing = authority.firstIndex(of: "]") else { return nil }
            suffix = authority[authority.index(after: closing)...]
        } else {
            suffix = authority.firstIndex(of: ":").map { authority[$0...] } ?? ""
        }
        if !suffix.isEmpty {
            guard suffix.first == ":" else { return nil }
            let port = suffix.dropFirst()
            guard !port.isEmpty, port.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
                  let value = Int(port), (1...65_535).contains(value),
                  components.port == value else { return nil }
        }
        return url
    }

    private static func hex(_ value: UInt8) -> UInt8? {
        switch value {
        case 48...57: value - 48
        case 65...70: value - 55
        case 97...102: value - 87
        default: nil
        }
    }
}
