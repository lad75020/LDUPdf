import Foundation
import Security
#if T035_TEST_HOST
@testable import LDUPdf
#endif

nonisolated enum SavedPDFSignatureVerifier {
    nonisolated enum Integrity: Equatable, Sendable { case valid, invalid }
    nonisolated enum Trust: Equatable, Sendable { case notEvaluated, trusted, untrusted }

    nonisolated struct Result: Equatable, Sendable {
        let integrity: Integrity
        let trust: Trust
    }

    static func verify(_ savedBytes: Data, fieldName: String, fieldReference: T035PDFReference,
                       anchors: [SecCertificate], verificationDate: Date,
                       safePoint: @escaping () throws -> Void = {}) throws -> Result {
        try safePoint()
        let signature: (contents: Data, span: Range<Int>)
        do {
            signature = try selectedSignature(savedBytes, fieldName: fieldName, fieldReference: fieldReference,
                safePoint: safePoint)
        } catch let error as OperationError where error.code == .invalidPDF || error.code == .unsupportedContent {
            try safePoint()
            return Result(integrity: .invalid, trust: .notEvaluated)
        }
        try safePoint()
        guard let cms = try detachedCMS(signature.contents, safePoint: safePoint) else {
            return Result(integrity: .invalid, trust: .notEvaluated)
        }
        try safePoint()
        var covered = Data(savedBytes.prefix(signature.span.lowerBound))
        covered.append(contentsOf: savedBytes.dropFirst(signature.span.upperBound))
        let verified = try verifyIntegrity(cms, covered: covered, safePoint: safePoint)
        try safePoint()
        guard let (signer, trust) = verified else {
            return Result(integrity: .invalid, trust: .notEvaluated)
        }
        let trustResult = try evaluateTrust(trust, signer: signer, anchors: anchors, date: verificationDate,
            safePoint: safePoint)
        try safePoint()
        return Result(integrity: .valid, trust: trustResult)
    }

    private static func selectedSignature(_ bytes: Data, fieldName: String, fieldReference: T035PDFReference,
                                          safePoint: @escaping () throws -> Void) throws -> (contents: Data, span: Range<Int>) {
        let syntax = try T035PDFSyntax(bytes, captureSignatureContents: true, safePoint: safePoint)
        func resolved(_ value: T035PDFValue?) throws -> T035PDFValue {
            try value.map(syntax.resolve) ?? .null
        }
        let catalog = try syntax.dictionary(syntax.root)
        guard catalog[syntax.key("Type")] == .name(syntax.key("Catalog")),
              catalog[syntax.key("A")] == nil, try resolved(catalog[syntax.key("Perms")]) == .null,
              let formValue = catalog[syntax.key("AcroForm")] else { throw syntax.unsupported() }
        let form = try syntax.dictionary(formValue)
        guard form[syntax.key("A")] == nil, let fieldList = form[syntax.key("Fields")] else { throw syntax.unsupported() }
        if let flag = form[syntax.key("NeedAppearances")], try syntax.resolve(flag) != .boolean(false) {
            throw syntax.unsupported()
        }
        var names = Set<Data>()
        var signatureValues = Set<T035PDFReference>()
        var selected: [Data: T035PDFValue]?
        for entry in try syntax.array(fieldList) {
            try safePoint()
            guard case .reference(let reference) = entry,
                  case .dictionary(let field) = try syntax.object(reference),
                  field[syntax.key("Parent")] == nil, field[syntax.key("Kids")] == nil, field[syntax.key("A")] == nil,
                  case .string(let name)? = field[syntax.key("T")], !name.isEmpty,
                  name.allSatisfy({ (32...126).contains($0) && $0 != 46 }),
                  names.insert(name).inserted else { throw syntax.unsupported() }
            if field[syntax.key("FT")] == .name(syntax.key("Sig")),
               case .reference(let value)? = field[syntax.key("V")], !signatureValues.insert(value).inserted {
                throw syntax.unsupported()
            }
            if reference == fieldReference, name == Data(fieldName.utf8) { selected = field }
        }
        guard let field = selected, field[syntax.key("FT")] == .name(syntax.key("Sig")),
              case .reference(let reference)? = field[syntax.key("V")],
              case .dictionary(let signature) = try syntax.object(reference),
              signature[syntax.key("Type")] == .name(syntax.key("Sig")),
              signature[syntax.key("Filter")] == .name(syntax.key("Adobe.PPKLite")),
              signature[syntax.key("SubFilter")] == .name(syntax.key("adbe.pkcs7.detached")),
              case .array(let ranges)? = signature[syntax.key("ByteRange")],
              case .string(let contents)? = signature[syntax.key("Contents")],
              let span = syntax.signatureContentsSpan(for: reference),
              span.lowerBound > 0, span.upperBound < bytes.count,
              ranges.count == 4, let firstOffset = syntax.integer(ranges[0]), firstOffset == 0,
              syntax.integer(ranges[1]) == span.lowerBound, syntax.integer(ranges[2]) == span.upperBound,
              syntax.integer(ranges[3]) == bytes.count - span.upperBound else {
            throw syntax.unsupported()
        }
        try syntax.requirePassiveSignatureProfile(field: fieldReference, signature: reference)
        return (contents, span)
    }

    private static func verifyIntegrity(_ cms: (message: Data, certificate: Data), covered: Data,
                                        safePoint: () throws -> Void) throws -> (SecCertificate, SecTrust)? {
        try safePoint()
        var decoder: CMSDecoder?
        guard CMSDecoderCreate(&decoder) == errSecSuccess, let decoder,
              try checkedSecurityCall(safePoint, {
                  cms.message.withUnsafeBytes { buffer in
                      guard let address = buffer.baseAddress else { return errSecParam }
                      return CMSDecoderUpdateMessage(decoder, address, buffer.count)
                  }
              }) == errSecSuccess,
              try checkedSecurityCall(safePoint, { CMSDecoderFinalizeMessage(decoder) }) == errSecSuccess,
              try checkedSecurityCall(safePoint, { CMSDecoderSetDetachedContent(decoder, covered as CFData) })
                == errSecSuccess else { return nil }
        var count = 0
        var signer: SecCertificate?
        var status = CMSSignerStatus.unsigned
        var trust: SecTrust?
        guard CMSDecoderGetNumSigners(decoder, &count) == errSecSuccess, count == 1,
              CMSDecoderCopySignerCert(decoder, 0, &signer) == errSecSuccess, let signer,
              SecCertificateCopyData(signer) as Data == cms.certificate,
              try checkedSecurityCall(safePoint, {
                  CMSDecoderCopySignerStatus(decoder, 0, SecPolicyCreateBasicX509(), false, &status, &trust, nil)
              }) == errSecSuccess,
              status == .valid, let trust else { return nil }
        return (signer, trust)
    }

    private static func checkedSecurityCall<Value>(_ safePoint: () throws -> Void, _ call: () -> Value) throws -> Value {
        try safePoint()
        let result = call()
        try safePoint()
        return result
    }

    private static func evaluateTrust(_ trust: SecTrust, signer: SecCertificate,
                                      anchors: [SecCertificate], date: Date, safePoint: () throws -> Void) throws -> Trust {
        guard !anchors.isEmpty, date.timeIntervalSinceReferenceDate.isFinite else { return .notEvaluated }
        guard let issuer = SecCertificateCopyNormalizedIssuerSequence(signer) else { return .untrusted }
        let matchingAnchors = try anchors.filter { anchor in
            try safePoint()
            guard let subject = SecCertificateCopyNormalizedSubjectSequence(anchor) else { return false }
            return CFEqual(subject, issuer)
        }
        try safePoint()
        guard !matchingAnchors.isEmpty else { return .untrusted }
        guard SecTrustSetAnchorCertificates(trust, matchingAnchors as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustSetVerifyDate(trust, date as CFDate) == errSecSuccess,
              SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess else { return .notEvaluated }
        guard try checkedSecurityCall(safePoint, { SecTrustEvaluateWithError(trust, nil) }),
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], chain.count == 2,
              CFEqual(chain[0], signer), try matchingAnchors.contains(where: { anchor in
                  try safePoint()
                  return CFEqual(anchor, chain[1])
              }) else {
            return .untrusted
        }
        return .trusted
    }

    private static func detachedCMS(_ padded: Data, safePoint: () throws -> Void) throws -> (message: Data, certificate: Data)? {
        let pkcs7OID: [UInt8] = [0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x07]
        var envelope = DERCursor(padded, bounds: padded.startIndex..<padded.endIndex)
        guard var contentInfo = envelope.child(0x30),
              try padded[envelope.position...].enumerated().allSatisfy({ offset, byte in
                  if offset.isMultiple(of: 4096) { try safePoint() }
                  return byte == 0
              }),
              let contentType = contentInfo.read(0x06), padded[contentType].elementsEqual(pkcs7OID + [0x02]),
              var explicit = contentInfo.child(0xa0), contentInfo.atEnd,
              var signed = explicit.child(0x30), explicit.atEnd,
              signed.read(0x02) != nil, signed.read(0x31) != nil,
              var encapsulated = signed.child(0x30),
              let dataType = encapsulated.read(0x06), padded[dataType].elementsEqual(pkcs7OID + [0x01]),
              encapsulated.atEnd,
              var certificates = signed.child(0xa0) else { return nil }
        let certificateStart = certificates.position
        guard var certificate = certificates.child(0x30), certificates.atEnd,
              var tbs = certificate.child(0x30) else { return nil }
        if tbs.peek == 0xa0, tbs.read(0xa0) == nil { return nil }
        guard let serial = tbs.read(0x02), tbs.read(0x30) != nil, let issuer = tbs.read(0x30),
              var signerInfos = signed.child(0x31), signed.atEnd,
              var signerInfo = signerInfos.child(0x30), signerInfos.atEnd, signerInfo.read(0x02) != nil,
              var identifier = signerInfo.child(0x30),
              let signerIssuer = identifier.read(0x30), padded[signerIssuer] == padded[issuer],
              let signerSerial = identifier.read(0x02), padded[signerSerial] == padded[serial],
              identifier.atEnd else { return nil }
        return (Data(padded[..<envelope.position]), Data(padded[certificateStart..<certificates.position]))
    }

    private nonisolated struct DERCursor {
        let bytes: Data
        let limit: Int
        private(set) var position: Int
        var atEnd: Bool { position == limit }
        var peek: UInt8? { atEnd ? nil : bytes[position] }

        init(_ bytes: Data, bounds: Range<Int>) {
            self.bytes = bytes
            limit = bounds.upperBound
            position = bounds.lowerBound
        }

        mutating func read(_ tag: UInt8) -> Range<Int>? {
            guard limit - position >= 2, bytes[position] == tag else { return nil }
            let marker = Int(bytes[position + 1])
            position += 2
            var length = marker
            if marker >= 0x80 {
                let octets = marker - 0x80
                guard (1...4).contains(octets), octets <= limit - position,
                      bytes[position] != 0 else { return nil }
                length = 0
                for _ in 0..<octets {
                    length = (length << 8) | Int(bytes[position])
                    position += 1
                }
                guard length >= 0x80 else { return nil }
            }
            guard length <= limit - position else { return nil }
            let bounds = position..<(position + length)
            position = bounds.upperBound
            return bounds
        }

        mutating func child(_ tag: UInt8) -> DERCursor? {
            guard let bounds = read(tag) else { return nil }
            return DERCursor(bytes, bounds: bounds)
        }
    }
}
