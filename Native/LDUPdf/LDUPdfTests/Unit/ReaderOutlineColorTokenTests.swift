import Foundation
import XCTest
@testable import LDUPdf

/// SOURCE ONLY. These call the exact pure helper used by the worker; no host
/// admission oracle, SDK serializer, qpdf parser or generated success flag.
@MainActor final class ReaderOutlineColorTokenTests: XCTestCase {
    private func read(_ bytes: Data, parents: [Int?] = [nil], counts: [Int?] = [nil]) throws -> [[Data]?] {
        try ReaderOutlineColorTokens.read(bytes, parents: parents, counts: counts, safePoint: {})
    }
    private func tokens(_ third: String = "0.6") -> [Data] { ["0.2", "0.4", third].map { Data($0.utf8) } }

    func testActualCapturedWhitespacePairHasTheSameBoundColorTokens() throws {
        let parents: [Int?] = [nil, 0, nil], counts: [Int?] = [1, nil, nil]
        let original = try read(ReaderColorCapturedPDFs.original(), parents: parents, counts: counts)
        let actualApplied = try read(ReaderColorCapturedPDFs.applied(), parents: parents, counts: counts)
        XCTAssertEqual(original, [nil, nil, tokens()]); XCTAssertEqual(actualApplied, original)
    }
    func testWhitespaceCommentsAndEscapedColorNameRetainExactTokens() throws {
        let original = try read(pdf(color: "/C [0.2 0.4 0.6]"))
        let spaced = try read(pdf(color: "/#43 [ 0.2 % /C [9 9 9]\n0.4\t0.6 ]"))
        XCTAssertEqual(original, [tokens()]); XCTAssertEqual(spaced, original)
    }
    func testDistinctDecimalsRemainDistinctEvenWhenBinaryConversionCollapses() throws {
        let original = try read(pdf())
        for decimal in ["0.6000000000000001", "0.60000000000000001", "0.6000000000000000000000000001", "0.60", "+0.6"] {
            let changed = try read(pdf(color: "/C [0.2 0.4 \(decimal)]"))
            XCTAssertNotEqual(original, changed, decimal)
            XCTAssertEqual(changed, [tokens(decimal)])
        }
        // No Double-based equality participates in production token comparison.
        XCTAssertEqual(Double("0.60000000000000001"), Double("0.6"))
    }
    func testPresenceAndComponentOrderRemainDistinct() throws {
        XCTAssertNotEqual(try read(pdf()), try read(pdf(color: "")))
        XCTAssertNotEqual(try read(pdf()), try read(pdf(color: "/C [0.6 0.4 0.2]")))
        XCTAssertEqual(try read(pdf(color: "")), [nil])
    }
    func testUnsupportedColorShapesNeverBecomeNumericProof() {
        for color in ["/C [0.2 0.4]", "/C [0.2 0.4 0.6 0]", "/C [0.2 false 0.6]",
                      "/C [0.2 0.4 5 0 R]", "/C 5 0 R", "/C null", "/C [0.2 0.4 6e-1]",
                      "/C [0.2 0.4 (0.6)]", "/C [0.2 0.4 /0.6]", "/C [0.2 0.4 .]", "/C [0.2 0.4 NaN]"] {
            XCTAssertThrowsError(try read(pdf(color: color)), color)
        }
    }
    func testDuplicateDecodedKeysAtEveryOwningLevelRefuse() {
        for body in ["/C [1 2 3] /#43 [1 2 3]", "/Fixture << /C 1 /#43 1 >>",
                     "/Fixture << /Parent 1 /#50arent 1 >>"] {
            XCTAssertThrowsError(try read(pdf(color: body)))
        }
        XCTAssertThrowsError(try read(pdf(catalogExtra: "/Outlines 3 0 R")))
        XCTAssertThrowsError(try read(pdf(trailerExtra: "/#52oot 1 0 R")))
    }
    func testStringsHexNamesCommentsNestedPrivateAndUnusedObjectsCannotSupplyColor() throws {
        let noise = #"/Private << /C [9 8 7] /Parent << /C [6 5 4] >> /Text (escaped\) /C [1 1 1] \( nested (text)) /Hex <2f43205b31203220335d> /Name /C#23 >>"#
        XCTAssertEqual(try read(pdf(color: "", nodeExtra: noise)), [nil])
        XCTAssertEqual(try read(pdf(color: "", nodeExtra: "% /C [1 2 3]\n")), [nil])
        XCTAssertEqual(try read(pdf(color: "", unused: "<< /C [1 2 3] >>")), [nil])
        XCTAssertEqual(try read(pdf(color: "", catalogExtra: "/Private << /C [1 2 3] >>", rootExtra: "/C [4 5 6]")), [nil])
        XCTAssertEqual(try read(pdf(color: "", unused: "<< /Length 10 >>\nstream\n/C [1 2 3]\nendstream")), [nil])
        // A stale unreferenced copy with the desired tokens cannot mask active loss.
        XCTAssertEqual(try read(pdf(color: "/C [0.2 0.4 0.6000000000000001]",
            unused: "<< /C [0.2 0.4 0.6] >>")), [tokens("0.6000000000000001")])
        XCTAssertEqual(try read(pdf(color: "/C [0.2 0.4 0.6000000000000001]",
            unused: "<< >>\nendobj\n4 0 obj\n<< /C [0.2 0.4 0.6] >>")), [tokens("0.6000000000000001")])
    }
    func testXrefHeaderGenerationAndCompleteObjectBindingAreMandatory() {
        for fault in ["offset", "header", "generation", "free", "overlap", "endobj", "stream", "xref-stream"] {
            XCTAssertThrowsError(try read(pdf(fault: fault)), fault)
        }
    }
    func testUnsupportedRevisionAndEncryptionProfilesRefuse() {
        for extra in ["/Prev 9", "/XRefStm 9", "/Encrypt 5 0 R"] {
            XCTAssertThrowsError(try read(pdf(trailerExtra: extra)))
        }
        XCTAssertThrowsError(try read(pdf(color: "/C 5 0 R", unused: "<< /Type /ObjStm /N 1 /First 4 /Length 0 >>\nstream\nendstream")))
    }
    func testCyclesAliasesTopologyAndCountMismatchRefuse() {
        XCTAssertThrowsError(try read(pdf(nodeExtra: "/Next 4 0 R")))
        XCTAssertThrowsError(try read(pdf(nodeExtra: "/First 4 0 R /Last 4 0 R /Count 1")))
        XCTAssertThrowsError(try read(pdf(), parents: [0]))
        XCTAssertThrowsError(try read(pdf(), counts: [0]))
        XCTAssertThrowsError(try read(pdf(nodeExtra: "/Count 1")))
    }
    func testTokenValueDepthNodeObjectAndByteCapsAreExplicitRefusals() {
        resourceRefusal(pdf(color: "/C [0.2 0.4 " + String(repeating: "1", count: 16_385) + "]"))
        resourceRefusal(pdf(nodeExtra: "/Private " + String(repeating: "[", count: 65) + "0" + String(repeating: "]", count: 65)))
        resourceRefusal(pdf(nodeExtra: "/Private [" + String(repeating: "0 ", count: 10_001) + "]"))
        let group = "[" + String(repeating: "0 ", count: 9_999) + "] "
        resourceRefusal(pdf(nodeExtra: "/Private [" + String(repeating: group, count: 11) + "]"))
        let longString = "(" + String(repeating: "A", count: 9_000) + ") "
        resourceRefusal(pdf(nodeExtra: "/Private [" + String(repeating: longString, count: 900) + "]"))
        resourceRefusal(pdf(nodeExtra: "/Private (" + String(repeating: "A", count: 16_385) + ")"))
        resourceRefusal(pdf(nodeExtra: "/" + String(repeating: "A", count: 16_385) + " 0"))
        let keys = (0...10_000).map { "/Key\($0) 0" }.joined(separator: " ")
        resourceRefusal(pdf(nodeExtra: "/Private << " + keys + " >>"))
        resourceRefusal(chain(count: 1_025))
        resourceRefusal(chain(count: 34, nested: true))
        resourceRefusal(pdf(fault: "objects"))
        resourceRefusal(Data(repeating: 32, count: 64 * 1_024 * 1_024 + 1))
    }
    func testCancellationFromSafePointIsPropagated() {
        XCTAssertThrowsError(try ReaderOutlineColorTokens.read(pdf(), parents: [nil], counts: [nil],
            safePoint: { throw OperationError(code: .cancelled) })) {
            XCTAssertEqual(($0 as? OperationError)?.code, .cancelled)
        }
    }

    private func resourceRefusal(_ bytes: Data, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try read(bytes), file: file, line: line) {
            XCTAssertEqual(($0 as? OperationError)?.code, .resourceLimit, file: file, line: line)
        }
    }

    /// Hand-authored object bodies and fixed-width xref records, independent of
    /// the producer and every SDK serializer under qualification.
    private func pdf(color: String = "/C [0.2 0.4 0.6]", nodeExtra: String = "",
                     catalogExtra: String = "", rootExtra: String = "", trailerExtra: String = "",
                     unused: String = "<< /C [9 9 9] >>", fault: String = "") -> Data {
        let node = "<< /Title (Sibling) /Parent 3 0 R \(color) \(nodeExtra) >>"
        return classic(["<< /Type /Catalog /Outlines 3 0 R \(catalogExtra) >>", "<< /Type /Pages /Count 0 /Kids [] >>",
            "<< /Type /Outlines /First 4 0 R /Last 4 0 R /Count 1 \(rootExtra) >>", node, unused], trailerExtra: trailerExtra, fault: fault)
    }
    private func classic(_ objects: [String], trailerExtra: String = "", fault: String = "") -> Data {
        var bytes = Data("%PDF-1.7\n".utf8), offsets = [0]
        for (index, object) in objects.enumerated() {
            offsets.append(bytes.count)
            let number = fault == "header" && index == 3 ? 44 : index + 1
            let generation = fault == "generation" && index == 3 ? 1 : 0
            let ending = fault == "endobj" && index == 3 ? "" : "endobj"
            let stream = fault == "stream" && index == 3 ? "\nstream\n/C [1 2 3]\nendstream" : ""
            bytes.append(Data("\(number) \(generation) obj\n\(object)\(stream)\n\(ending)\n".utf8))
        }
        let xref = bytes.count
        if fault == "xref-stream" {
            bytes.append(Data("20 0 obj\n<< /Type /XRef /Length 0 >>\nstream\nendstream\nendobj\nstartxref\n\(xref)\n%%EOF\n".utf8))
            return bytes
        }
        bytes.append(Data("xref\n0 \(fault == "objects" ? 100001 : objects.count + 1)\n0000000000 65535 f \n".utf8))
        for index in 1...objects.count {
            var offset = offsets[index]
            if index == 4 && fault == "offset" { offset += 1 }
            if index == 4 && fault == "overlap" { offset = offsets[3] }
            let flag = index == 4 && fault == "free" ? "f" : "n"
            bytes.append(Data(String(format: "%010d 00000 %@ \n", offset, flag).utf8))
        }
        bytes.append(Data("trailer\n<< /Size \(objects.count + 1) /Root 1 0 R \(trailerExtra) >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return bytes
    }
    private func chain(count: Int, nested: Bool = false) -> Data {
        var objects = ["<< /Type /Catalog /Outlines 2 0 R >>",
            "<< /Type /Outlines /First 3 0 R /Last \(nested ? 3 : count + 2) 0 R /Count \(count) >>"]
        for index in 0..<count {
            let id = index + 3
            let parent = nested && index > 0 ? id - 1 : 2
            let links: String
            if nested { links = index + 1 < count ? "/First \(id + 1) 0 R /Last \(id + 1) 0 R /Count \(count - index - 1)" : "" }
            else { links = (index > 0 ? "/Prev \(id - 1) 0 R " : "") + (index + 1 < count ? "/Next \(id + 1) 0 R" : "") }
            objects.append("<< /Title (Node) /Parent \(parent) 0 R \(links) /C [0.2 0.4 0.6] >>")
        }
        return classic(objects)
    }
}

/// Exact synthetic worker capture bytes, embedded to avoid test-bundle paths or
/// membership/resource changes. Original and final applied PDFs are NOT SDK
/// reserializations manufactured by this qualification test.
nonisolated enum ReaderColorCapturedPDFs {
    static func original() throws -> Data {
        guard let bytes = Data(base64Encoded: """
            JVBERi0xLjcKMSAwIG9iago8PCAvVHlwZSAvQ2F0YWxvZyAvUGFnZXMgMiAwIFIgL091dGxpbmVzIDkgMCBSID4+CmVuZG9iagoyIDAgb2JqCjw8IC9UeXBl
            IC9QYWdlcyAvS2lkcyBbMyAwIFIgNCAwIFJdIC9Db3VudCAyID4+CmVuZG9iagozIDAgb2JqCjw8IC9UeXBlIC9QYWdlIC9QYXJlbnQgMiAwIFIgL01lZGlh
            Qm94IFswIDAgMjAwIDIwMF0gL1Jlc291cmNlcyA8PCAvRm9udCA8PCAvRjEgNyAwIFIgPj4gPj4gL0NvbnRlbnRzIDUgMCBSIC9Bbm5vdHMgWzEzIDAgUl0g
            Pj4KZW5kb2JqCjQgMCBvYmoKPDwgL1R5cGUgL1BhZ2UgL1BhcmVudCAyIDAgUiAvTWVkaWFCb3ggWzAgMCAyMDAgMjAwXSAvUm90YXRlIDkwIC9SZXNvdXJj
            ZXMgPDwgL0ZvbnQgPDwgL0YxIDcgMCBSID4+ID4+IC9Db250ZW50cyA2IDAgUiA+PgplbmRvYmoKNSAwIG9iago8PCAvTGVuZ3RoIDQ0ID4+CnN0cmVhbQpC
            VCAvRjEgMTQgVGYgMjAgMTIwIFRkIChuZXN0ZWQgZmlyc3QpIFRqIEVUCmVuZHN0cmVhbQplbmRvYmoKNiAwIG9iago8PCAvTGVuZ3RoIDQ1ID4+CnN0cmVh
            bQpCVCAvRjEgMTQgVGYgMjAgMTIwIFRkIChuZXN0ZWQgc2Vjb25kKSBUaiBFVAplbmRzdHJlYW0KZW5kb2JqCjcgMCBvYmoKPDwgL1R5cGUgL0ZvbnQgL1N1
            YnR5cGUgL1R5cGUxIC9CYXNlRm9udCAvSGVsdmV0aWNhID4+CmVuZG9iago4IDAgb2JqCjw8IC9UaXRsZSAoQm9va21hcmsgZml4dHVyZSkgL0F1dGhvciAo
            U3ludGhldGljKSAvU3ViamVjdCAoUHJlc2VydmUpID4+CmVuZG9iago5IDAgb2JqCjw8IC9UeXBlIC9PdXRsaW5lcyAvRmlyc3QgMTAgMCBSIC9MYXN0IDEy
            IDAgUiAvQ291bnQgMyA+PgplbmRvYmoKMTAgMCBvYmoKPDwgL1RpdGxlIChQYXJlbnQpIC9QYXJlbnQgOSAwIFIgL0ZpcnN0IDExIDAgUiAvTGFzdCAxMSAw
            IFIgL05leHQgMTIgMCBSIC9Db3VudCAxIC9EZXN0IFszIDAgUiAvWFlaIDIwIDEwMCBudWxsXSA+PgplbmRvYmoKMTEgMCBvYmoKPDwgL1RpdGxlIChDaGls
            ZCkgL1BhcmVudCAxMCAwIFIgL0Rlc3QgWzQgMCBSIC9YWVogNDAgODAgbnVsbF0gPj4KZW5kb2JqCjEyIDAgb2JqCjw8IC9UaXRsZSAoU2libGluZykgL0Yg
            MiAvQyBbMC4yIDAuNCAwLjZdIC9GaXh0dXJlUHJpdmF0ZSA8PCAvVmFsdWUgKHJldGFpbiBtZSkgPj4gL1BhcmVudCA5IDAgUiAvUHJldiAxMCAwIFIgL0Rl
            c3QgWzMgMCBSIC9YWVogMzAgNzAgbnVsbF0gPj4KZW5kb2JqCjEzIDAgb2JqCjw8IC9UeXBlIC9Bbm5vdCAvU3VidHlwZSAvVGV4dCAvUmVjdCBbMTAgMTAg
            MzAgMzBdIC9Db250ZW50cyAoa2VwdCBhbm5vdGF0aW9uKSAvTmFtZSAvTm90ZSA+PgplbmRvYmoKeHJlZgowIDE0CjAwMDAwMDAwMDAgNjU1MzUgZiAKMDAw
            MDAwMDAwOSAwMDAwMCBuIAowMDAwMDAwMDc0IDAwMDAwIG4gCjAwMDAwMDAxMzcgMDAwMDAgbiAKMDAwMDAwMDI4MCAwMDAwMCBuIAowMDAwMDAwNDE3IDAw
            MDAwIG4gCjAwMDAwMDA1MTAgMDAwMDAgbiAKMDAwMDAwMDYwNCAwMDAwMCBuIAowMDAwMDAwNjc0IDAwMDAwIG4gCjAwMDAwMDA3NjEgMDAwMDAgbiAKMDAw
            MDAwMDgzNCAwMDAwMCBuIAowMDAwMDAwOTY2IDAwMDAwIG4gCjAwMDAwMDEwNDggMDAwMDAgbiAKMDAwMDAwMTIwNyAwMDAwMCBuIAp0cmFpbGVyCjw8IC9T
            aXplIDE0IC9Sb290IDEgMCBSIC9JbmZvIDggMCBSID4+CnN0YXJ0eHJlZgoxMzE3CiUlRU9GCg==
            """, options: .ignoreUnknownCharacters) else { throw OperationError(code: .verificationFailed) }
        return bytes
    }
    static func applied() throws -> Data {
        guard let bytes = Data(base64Encoded: """
            JVBERi0xLjcKJb/3ov4KMSAwIG9iago8PCAvT3V0bGluZXMgOSAwIFIgL1BhZ2VzIDIgMCBSIC9UeXBlIC9DYXRhbG9nID4+CmVuZG9iagoyIDAgb2JqCjw8
            IC9Db3VudCAyIC9LaWRzIFsgMyAwIFIgNCAwIFIgXSAvVHlwZSAvUGFnZXMgPj4KZW5kb2JqCjMgMCBvYmoKPDwgL0Fubm90cyBbIDEzIDAgUiBdIC9Db250
            ZW50cyA1IDAgUiAvTWVkaWFCb3ggWyAwIDAgMjAwIDIwMCBdIC9QYXJlbnQgMiAwIFIgL1Jlc291cmNlcyA8PCAvRm9udCA8PCAvRjEgNyAwIFIgPj4gPj4g
            L1R5cGUgL1BhZ2UgPj4KZW5kb2JqCjQgMCBvYmoKPDwgL0NvbnRlbnRzIDYgMCBSIC9NZWRpYUJveCBbIDAgMCAyMDAgMjAwIF0gL1BhcmVudCAyIDAgUiAv
            UmVzb3VyY2VzIDw8IC9Gb250IDw8IC9GMSA3IDAgUiA+PiA+PiAvUm90YXRlIDkwIC9UeXBlIC9QYWdlID4+CmVuZG9iago1IDAgb2JqCjw8IC9MZW5ndGgg
            NDQgPj4Kc3RyZWFtCkJUIC9GMSAxNCBUZiAyMCAxMjAgVGQgKG5lc3RlZCBmaXJzdCkgVGogRVQKZW5kc3RyZWFtCmVuZG9iago2IDAgb2JqCjw8IC9MZW5n
            dGggNDUgPj4Kc3RyZWFtCkJUIC9GMSAxNCBUZiAyMCAxMjAgVGQgKG5lc3RlZCBzZWNvbmQpIFRqIEVUCmVuZHN0cmVhbQplbmRvYmoKNyAwIG9iago8PCAv
            QmFzZUZvbnQgL0hlbHZldGljYSAvU3VidHlwZSAvVHlwZTEgL1R5cGUgL0ZvbnQgPj4KZW5kb2JqCjggMCBvYmoKPDwgL0F1dGhvciAoU3ludGhldGljKSAv
            U3ViamVjdCAoUHJlc2VydmUpIC9UaXRsZSAoQm9va21hcmsgZml4dHVyZSkgPj4KZW5kb2JqCjkgMCBvYmoKPDwgL0NvdW50IDMgL0ZpcnN0IDEwIDAgUiAv
            TGFzdCAxMiAwIFIgL1R5cGUgL091dGxpbmVzID4+CmVuZG9iagoxMCAwIG9iago8PCAvQ291bnQgMSAvRGVzdCBbIDMgMCBSIC9YWVogMjAgMTAwIG51bGwg
            XSAvRmlyc3QgMTEgMCBSIC9MYXN0IDExIDAgUiAvTmV4dCAxMiAwIFIgL1BhcmVudCA5IDAgUiAvVGl0bGUgKFJlbmFtZWQpID4+CmVuZG9iagoxMSAwIG9i
            ago8PCAvRGVzdCBbIDQgMCBSIC9YWVogNDAgODAgbnVsbCBdIC9QYXJlbnQgMTAgMCBSIC9UaXRsZSAoQ2hpbGQpID4+CmVuZG9iagoxMiAwIG9iago8PCAv
            QyBbIDAuMiAwLjQgMC42IF0gL0Rlc3QgWyAzIDAgUiAvWFlaIDMwIDcwIG51bGwgXSAvRiAyIC9GaXh0dXJlUHJpdmF0ZSA8PCAvVmFsdWUgKHJldGFpbiBt
            ZSkgPj4gL1BhcmVudCA5IDAgUiAvUHJldiAxMCAwIFIgL1RpdGxlIChTaWJsaW5nKSA+PgplbmRvYmoKMTMgMCBvYmoKPDwgL0NvbnRlbnRzIChrZXB0IGFu
            bm90YXRpb24pIC9OYW1lIC9Ob3RlIC9SZWN0IFsgMTAgMTAgMzAgMzAgXSAvU3VidHlwZSAvVGV4dCAvVHlwZSAvQW5ub3QgPj4KZW5kb2JqCnhyZWYKMCAx
            NAowMDAwMDAwMDAwIDY1NTM1IGYgCjAwMDAwMDAwMTUgMDAwMDAgbiAKMDAwMDAwMDA4MCAwMDAwMCBuIAowMDAwMDAwMTQ1IDAwMDAwIG4gCjAwMDAwMDAy
            OTIgMDAwMDAgbiAKMDAwMDAwMDQzMSAwMDAwMCBuIAowMDAwMDAwNTI0IDAwMDAwIG4gCjAwMDAwMDA2MTggMDAwMDAgbiAKMDAwMDAwMDY4OCAwMDAwMCBu
            IAowMDAwMDAwNzc1IDAwMDAwIG4gCjAwMDAwMDA4NDggMDAwMDAgbiAKMDAwMDAwMDk4MyAwMDAwMCBuIAowMDAwMDAxMDY3IDAwMDAwIG4gCjAwMDAwMDEy
            MzAgMDAwMDAgbiAKdHJhaWxlciA8PCAvSW5mbyA4IDAgUiAvUm9vdCAxIDAgUiAvU2l6ZSAxNCAvSUQgWzwyMmExNjk3OWE3NTI2MDljOTE2YmJiZGVhMTcz
            ZGJiYj48MjJhMTY5NzlhNzUyNjA5YzkxNmJiYmRlYTE3M2RiYmI+XSA+PgpzdGFydHhyZWYKMTM0MgolJUVPRgo=
            """, options: .ignoreUnknownCharacters) else { throw OperationError(code: .verificationFailed) }
        return bytes
    }
}
