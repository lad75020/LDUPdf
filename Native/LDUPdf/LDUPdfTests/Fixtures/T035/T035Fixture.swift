import Foundation
import PDFKit
import XCTest

/// Literal classic-xref, no-/AP fixtures. This is a test writer, never a
/// production serializer or a PDFKit-generated expectation.
nonisolated enum T035Fixture {
    static let payload = Data([0, 1, 2, 255, 10, 13, 37, 80, 68, 70])

    static func pdf(link: String = "/A << /S /URI /URI (https://example.com/old) >>",
                    extra: String = "", attachment: Bool = false, attachmentFileName: String? = nil,
                    trailerID: String? = nil) -> Data {
        let stream = "q 0.2 0.4 0.6 rg 20 20 30 30 re f Q\n"
        var objects = [
            "<< /Type /Catalog /Pages 2 0 R /T035Private << /Canary (catalog-retained) >> >>",
            "<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Resources << >> /Contents 5 0 R /Annots [6 0 R 7 0 R\(attachment ? " 9 0 R" : "")] /T035Canary (selected-page) >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Resources << >> /Contents 5 0 R /T035Canary (unselected-page) >>",
            "<< /Length \(stream.utf8.count) >>\nstream\n\(stream)endstream",
            "<< /Type /Annot /Subtype /Link /Rect [50 100 150 130] /Border [0 0 0] /NM (not-an-authority) /T035Private (link-retained) \(link) \(extra) >>",
            "<< /Type /Annot /Subtype /Text /Rect [200 200 220 220] /Contents (unrelated-note) /NM (also-not-an-authority) >>",
            "<< /Title (T035 independent fixture) /Author (Synthetic) /T035Private (info-retained) >>"
        ].map { Data($0.utf8) }
        if attachment {
            objects.append(Data("<< /Type /Annot /Subtype /FileAttachment /Rect [20 300 40 320] /FS 10 0 R /Contents (selected attachment) >>".utf8))
            let unicodeName = attachmentFileName.map { name in
                "<FEFF" + name.utf16.map { String(format: "%04X", $0) }.joined() + ">"
            } ?? "(sample.bin)"
            objects.append(Data("<< /Type /Filespec /F (sample.bin) /UF \(unicodeName) /EF << /F 11 0 R /UF 11 0 R >> >>".utf8))
            var embedded = Data("<< /Type /EmbeddedFile /Length \(payload.count) /Params << /Size \(payload.count) >> >>\nstream\n".utf8)
            embedded.append(payload); embedded.append(Data("\nendstream".utf8)); objects.append(embedded)
        }
        return write(objects, trailerID: trailerID)
    }

    static func write(_ objects: [Data], trailerID: String? = nil) -> Data {
        var result = Data("%PDF-1.7\n%T035 synthetic\n".utf8), offsets = [0]
        for (index, object) in objects.enumerated() {
            offsets.append(result.count)
            result.append(Data("\(index + 1) 0 obj\n".utf8)); result.append(object)
            result.append(Data("\nendobj\n".utf8))
        }
        let xref = result.count
        result.append(Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8))
        for offset in offsets.dropFirst() { result.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        result.append(Data("trailer\n<< /Size \(objects.count + 1) /Root 1 0 R /Info 8 0 R\(trailerID.map { " /ID " + $0 } ?? "") >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return result
    }

    /// Same-length lexical damage leaves xref valid and isolates the loss.
    static func replacing(_ bytes: Data, _ old: String, _ new: String) throws -> Data {
        guard old.utf8.count == new.utf8.count,
              let range = bytes.range(of: Data(old.utf8)) else { throw CocoaError(.fileReadCorruptFile) }
        var copy = bytes; copy.replaceSubrange(range, with: Data(new.utf8)); return copy
    }

    /// Rebuild exact parsed objects from an ACTUAL successful candidate. The
    /// sole semantic delta is one reachable untouched Contents stream's encoded
    /// representation/transport dictionary. No PDFKit reserialization side effects.
    static func recompressUntouchedStream(_ bytes: Data) throws -> Data {
        let syntax = try T035PDFSyntax(bytes), pages = try syntax.pageReferences()
        let page = try syntax.dictionary(.reference(pages[1]))
        guard case .reference(let selected)? = page[Data("Contents".utf8)],
              case .stream(var dictionary, let raw) = try syntax.object(selected),
              dictionary[Data("Filter".utf8)] == nil, dictionary[Data("DecodeParms".utf8)] == nil,
              case .number(let sizeText)? = syntax.trailer[Data("Size".utf8)], let size = Int(sizeText),
              (2...20_000).contains(size), raw.count < 65536 else { throw CocoaError(.fileReadCorruptFile) }
        let decoded = try syntax.decodedStream(raw, dictionary: dictionary)
        XCTAssertEqual(raw, decoded)
        let n = UInt16(raw.count), complement = ~n
        var encoded = Data([0x78, 0x01, 0x01, UInt8(truncatingIfNeeded: n), UInt8(n >> 8),
            UInt8(truncatingIfNeeded: complement), UInt8(complement >> 8)])
        encoded.append(raw)
        var a: UInt32 = 1, b: UInt32 = 0
        for byte in raw { a = (a + UInt32(byte)) % 65521; b = (b + a) % 65521 }
        let checksum = (b << 16) | a
        encoded.append(contentsOf: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: checksum >> $0) })
        XCTAssertEqual(try T035Flate.decode(encoded, limit: raw.count), decoded)
        dictionary[Data("Length".utf8)] = .number(String(encoded.count))
        dictionary[Data("Filter".utf8)] = .name(Data("FlateDecode".utf8))
        let mutated = T035PDFValue.stream(dictionary, encoded)
        func name(_ data: Data) -> String { "/" + data.map { String(format: "#%02X", $0) }.joined() }
        func encode(_ value: T035PDFValue) throws -> Data {
            let text: String
            switch value {
            case .null: text = "null"
            case .boolean(let b): text = b ? "true" : "false"
            case .number(let n): text = n
            case .name(let n): text = name(n)
            case .string(let d): text = "<" + d.map { String(format: "%02X", $0) }.joined() + ">"
            case .reference(let r): text = "\(r.object) \(r.generation) R"
            case .array(let a):
                var result = Data("[ ".utf8)
                for v in a { result.append(try encode(v)); result.append(32) }
                result.append(93); return result
            case .dictionary(let d):
                var result = Data("<< ".utf8)
                for k in d.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
                    result.append(Data((name(k) + " ").utf8)); result.append(try encode(d[k]!)); result.append(32)
                }
                result.append(Data(">>".utf8)); return result
            case .stream(let d, let data):
                var result = try encode(.dictionary(d)); result.append(Data("\nstream\n".utf8))
                result.append(data); result.append(Data("\nendstream".utf8)); return result
            }
            return Data(text.utf8)
        }
        var result = Data("%PDF-1.7\n".utf8), offsets = [0]
        for number in 1..<size {
            let ref = T035PDFReference(object: number, generation: 0)
            offsets.append(result.count); result.append(Data("\(number) 0 obj\n".utf8))
            result.append(try encode(ref == selected ? mutated : syntax.object(ref)))
            result.append(Data("\nendobj\n".utf8))
        }
        let xref = result.count
        result.append(Data("xref\n0 \(size)\n0000000000 65535 f \n".utf8))
        for offset in offsets.dropFirst() { result.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        result.append(Data("trailer\n".utf8)); result.append(try encode(.dictionary(syntax.trailer)))
        result.append(Data("\nstartxref\n\(xref)\n%%EOF\n".utf8))
        let checked = try T035PDFSyntax(result)
        XCTAssertEqual(checked.trailer, syntax.trailer)
        for number in 1..<size {
            let ref = T035PDFReference(object: number, generation: 0)
            XCTAssertEqual(try checked.object(ref), try (ref == selected ? mutated : syntax.object(ref)))
        }
        return result
    }

    static func permissionPDF(locked: Bool) throws -> Data {
        guard let document = PDFDocument(data: pdf()), let output = document.dataRepresentation(options: [
            PDFDocumentWriteOption.userPasswordOption: locked ? "t035-synthetic-user" : "",
            PDFDocumentWriteOption.ownerPasswordOption: "t035-synthetic-owner",
            PDFDocumentWriteOption.accessPermissionsOption: NSNumber(value: 0)
        ]) else { throw CocoaError(.fileReadCorruptFile) }
        return output
    }
}
