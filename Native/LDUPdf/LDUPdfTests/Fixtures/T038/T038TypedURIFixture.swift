import CoreGraphics
import CryptoKit
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// Independent literal inputs/readback. No PDF writer SDK or native author API.
nonisolated enum T038TypedURIFixture {
    static func hash(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
    static func key(_ text: String) -> Data { Data(text.utf8) }
    static func quad(_ x: Double, _ y: Double, _ width: Double = 150, _ height: Double = 30) -> PDFQuad {
        .init(lowerLeft: .init(x: x, y: y), lowerRight: .init(x: x+width, y: y),
              upperRight: .init(x: x+width, y: y+height), upperLeft: .init(x: x, y: y+height))
    }
    // The following constructor body is copied byte-for-byte from the UI
    // target's private helper; the handoff records both body hashes.
    static func ownedUIInput() throws -> Data { try linksPDF() }
    private static func linksPDF() throws -> Data {
        var objects = [Int: String](), order: [Int] = []
        func object(_ id: Int, _ body: String) { objects[id] = body; order.append(id) }
        func stream(_ text: String) -> String {
            let content = "BT\n/F1 14 Tf\n72 700 Td\n(\(text)) Tj\nET\n"
            return "<< /Length \(content.utf8.count) >>\nstream\n\(content)endstream"
        }
        object(1, "<< /Type /Catalog /Pages 2 0 R >>")
        object(2, "<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] >>")
        object(3, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 5 0 R >> >> /Contents 6 0 R /Annots [7 0 R 8 0 R] >>")
        object(4, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 5 0 R >> >> /Contents 9 0 R >>")
        object(5, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
        object(6, stream("links page"))
        object(7, "<< /Type /Annot /Subtype /Link /Rect [100 600 250 630] /F 4 /Border [0 0 1] /A 10 0 R >>")
        object(8, "<< /Type /Annot /Subtype /Link /Rect [100 500 250 530] /F 4 /Border [0 0 1] /A 11 0 R >>")
        object(9, stream("internal destination"))
        object(10, "<< /S /URI /URI (https://example.com/path) >>")
        object(11, "<< /S /GoTo /D [4 0 R /XYZ 72 700 null] >>")
        var bytes = Data("%PDF-1.4\n".utf8)
        var offsets = [Int: Int]()
        for id in order {
            offsets[id] = bytes.count
            bytes.append(Data("\(id) 0 obj\n\(objects[id]!)\nendobj\n".utf8))
        }
        let xref = bytes.count
        bytes.append(Data("xref\n0 \(order.count + 1)\n0000000000 65535 f \n".utf8))
        for id in order {
            bytes.append(Data(String(format: "%010d 00000 n \n", offsets[id]!).utf8))
        }
        bytes.append(Data("trailer\n<< /Size \(order.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return bytes
    }

    /// Separate authored Info/private/alias control; never substitutes for UI input.
    static func sharedActionInput(existingIDs: Bool) -> Data {
        func d(_ text: String) -> Data { Data(text.utf8) }
        func stream(_ text: String) -> Data {
            let bytes = "BT\n/F1 14 Tf\n72 700 Td\n(\(text)) Tj\nET\n"
            return d("<< /Length \(bytes.utf8.count) >>\nstream\n\(bytes)endstream")
        }
        let objects = [
            d("<< /Type /Catalog /Pages 2 0 R /TypedPrivate << /URIAction 10 0 R /FontAlias 5 0 R /BorderAlias 14 0 R >> >>"),
            d("<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] >>"),
            d("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 5 0 R >> >> /Contents 6 0 R /Annots [7 0 R 8 0 R] >>"),
            d("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 5 0 R >> >> /Contents 9 0 R /Annots [13 0 R] >>"),
            d("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"),
            stream("links page"),
            d("<< /Type /Annot /Subtype /Link /Rect [100 600 250 630] /F 4 /Border 14 0 R /P 3 0 R /NM (selected-retained) /Contents (keep selected contents) /M (D:20260102030405Z) /A 10 0 R >>"),
            d("<< /Type /Annot /Subtype /Link /Rect [100 500 250 530] /F 4 /Border [0 0 1] /A 11 0 R >>"),
            stream("internal destination"),
            d("<< /Type /Action /S /URI /URI (https://example.com/path) >>"),
            d("<< /Type /Action /S /GoTo /D [4 0 R /XYZ 72 700 null] >>"),
            d("<< /Title (typed title retained) /Author (Synthetic) /Producer (exact original producer) /CreationDate (D:20260102030405Z) /ModDate (D:20260203040506Z) /TypedPrivate << /SourceFont 5 0 R /SourceURIAction 10 0 R /Canary (physical info private field) >> >>"),
            d("<< /Type /Annot /Subtype /Link /Rect [100 600 250 630] /F 4 /Border 14 0 R /P 4 0 R /A 10 0 R >>"),
            d("[0 0 1]")]
        var bytes = d("%PDF-1.4\n"), offsets = [0]
        for (index, object) in objects.enumerated() {
            offsets.append(bytes.count); bytes.append(d("\(index+1) 0 obj\n")); bytes.append(object); bytes.append(d("\nendobj\n"))
        }
        let xref = bytes.count
        bytes.append(d("xref\n0 \(objects.count+1)\n0000000000 65535 f \n"))
        for offset in offsets.dropFirst() { bytes.append(d(String(format: "%010d 00000 n \n", offset))) }
        let ids = existingIDs ? " /ID [<0011223344556677> <8899AABBCCDDEEFF>]" : ""
        bytes.append(d("trailer\n<< /Size \(objects.count+1) /Root 1 0 R /Info 12 0 R\(ids) >>\nstartxref\n\(xref)\n%%EOF\n"))
        return bytes
    }

    struct Observation: Codable, Sendable {
        let sha256: String, infoPresent: Bool, idsPresent: Bool
        let titleBytesSHA256: String?, producerBytesSHA256: String?
        let contentSHA256: [String], fontNames: [String]
        let pageAnnotationCounts: [Int], globalActionAliasIntact: Bool?
    }
    static func observe(_ data: Data, shared: Bool) throws -> Observation {
        let syntax = try T035PDFSyntax(data), pages = try syntax.pageReferences()
        let provider = try XCTUnwrap(CGDataProvider(data: data as CFData)), cg = try XCTUnwrap(CGPDFDocument(provider))
        let native = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(cg.numberOfPages, 2); XCTAssertEqual(native.pageCount, 2)
        var contents: [String] = [], fonts: [String] = [], counts: [Int] = []
        for index in pages.indices {
            let page = try syntax.dictionary(.reference(pages[index]))
            let contentValue = try XCTUnwrap(page[key("Contents")])
            guard case .stream(_, let encoded) = try syntax.resolve(contentValue) else { throw OperationError(code: .verificationFailed) }
            contents.append(hash(encoded))
            let resources = try syntax.dictionary(XCTUnwrap(page[key("Resources")]))
            let fontDict = try syntax.dictionary(XCTUnwrap(resources[key("Font")]))
            let font = try syntax.dictionary(XCTUnwrap(fontDict[key("F1")]))
            XCTAssertEqual(font[key("Subtype")], .name(key("Type1")))
            XCTAssertEqual(font[key("BaseFont")], .name(key("Helvetica")))
            fonts.append("Helvetica")
            counts.append(try syntax.annotations(page: pages[index]).count)
            XCTAssertEqual(native.page(at: index)?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                           index == 0 ? "links page" : "internal destination")
        }
        var info: [Data: T035PDFValue] = [:]
        if let value = syntax.trailer[key("Info")] { info = try syntax.dictionary(value) }
        func stringHash(_ name: String) throws -> String? {
            guard let value = info[key(name)] else { return nil }
            guard case .string(let bytes) = try syntax.resolve(value) else { throw OperationError(code: .verificationFailed) }
            return hash(bytes)
        }
        var alias: Bool?
        if shared {
            let catalog = try syntax.dictionary(syntax.root)
            let privateData = try syntax.dictionary(XCTUnwrap(catalog[key("TypedPrivate")]))
            let retained = try syntax.dictionary(try syntax.annotations(page: pages[1])[0])
            let action = try XCTUnwrap(retained[key("A")])
            XCTAssertEqual(info[key("Title")], .string(Data("typed title retained".utf8)))
            XCTAssertEqual(info[key("Producer")], .string(Data("exact original producer".utf8)))
            XCTAssertEqual(info[key("CreationDate")], .string(Data("D:20260102030405Z".utf8)))
            XCTAssertEqual(info[key("ModDate")], .string(Data("D:20260203040506Z".utf8)))
            let infoPrivate = try syntax.dictionary(XCTUnwrap(info[key("TypedPrivate")]))
            XCTAssertEqual(infoPrivate[key("Canary")], .string(Data("physical info private field".utf8)))
            let resources = try syntax.dictionary(XCTUnwrap(try syntax.dictionary(.reference(pages[1]))[key("Resources")]))
            let font = try syntax.dictionary(XCTUnwrap(resources[key("Font")]))[key("F1")]
            alias = action == privateData[key("URIAction")] && action == infoPrivate[key("SourceURIAction")]
                && font == privateData[key("FontAlias")] && font == infoPrivate[key("SourceFont")]
                && retained[key("Border")] == privateData[key("BorderAlias")]
            guard case .reference = action else { throw OperationError(code: .verificationFailed) }
            let rawAction = try syntax.dictionary(action)
            XCTAssertEqual(rawAction[key("URI")], .string(Data("https://example.com/path".utf8)))
            XCTAssertEqual(rawAction[key("Type")], .name(key("Action")))
            XCTAssertEqual(try syntax.array(XCTUnwrap(retained[key("Border")])), [.number("0"), .number("0"), .number("1")])
        }
        return try Observation(sha256: hash(data), infoPresent: syntax.trailer[key("Info")] != nil,
            idsPresent: syntax.trailer[key("ID")] != nil, titleBytesSHA256: stringHash("Title"),
            producerBytesSHA256: stringHash("Producer"), contentSHA256: contents, fontNames: fonts,
            pageAnnotationCounts: counts, globalActionAliasIntact: alias)
    }

    static func checkDelta(_ before: Data, _ after: Data, page: Int, index: Int,
                           change: T035Conservation.Change, uri: String?, shared: Bool) throws -> Observation {
        // Independent parser/CG conservation is unchanged. Additional literal
        // physical checks below do not infer facts from payload substrings.
        try T035Conservation.verify(source: before, candidate: after, pageIndex: page, annotationIndex: index, operation: change)
        let old = try observe(before, shared: shared), new = try observe(after, shared: shared)
        XCTAssertEqual(new.infoPresent, old.infoPresent); XCTAssertEqual(new.idsPresent, old.idsPresent)
        XCTAssertEqual(new.titleBytesSHA256, old.titleBytesSHA256); XCTAssertEqual(new.producerBytesSHA256, old.producerBytesSHA256)
        XCTAssertEqual(new.contentSHA256, old.contentSHA256); XCTAssertEqual(new.fontNames, old.fontNames)
        if shared { XCTAssertEqual(new.globalActionAliasIntact, true) }
        let syntax = try T035PDFSyntax(after), pages = try syntax.pageReferences()
        let native = try XCTUnwrap(PDFDocument(data: after))
        if let uri {
            let values = try syntax.annotations(page: pages[page]), raw = try syntax.dictionary(values[index])
            let action = try syntax.dictionary(XCTUnwrap(raw[key("A")]))
            XCTAssertNil(raw[key("Dest")]); XCTAssertNil(action[key("D")])
            XCTAssertEqual(action[key("S")], .name(key("URI")))
            // Existing admitted canonical URI is ASCII in these literal controls.
            XCTAssertEqual(action[key("URI")], .string(Data(uri.utf8)))
            XCTAssertEqual(native.page(at: page)?.annotations[index].url?.absoluteString, uri)
            if change == .add {
                XCTAssertEqual(Set(raw.keys), Set(["Type", "Subtype", "Rect", "Border", "A"].map(key)))
                XCTAssertEqual(try syntax.array(XCTUnwrap(raw[key("Border")])), [.number("0"), .number("0"), .number("0")])
            } else if shared {
                XCTAssertEqual(action[key("Type")], .name(key("Action")))
                // Selected action MUST detach from the retained source alias.
                let catalog = try syntax.dictionary(syntax.root)
                let privateData = try syntax.dictionary(XCTUnwrap(catalog[key("TypedPrivate")]))
                XCTAssertNotEqual(raw[key("A")], privateData[key("URIAction")])
            }
        }
        return new
    }
}
