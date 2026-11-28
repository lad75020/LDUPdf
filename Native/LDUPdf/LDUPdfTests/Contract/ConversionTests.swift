import CoreGraphics
import CryptoKit
import Foundation

import ImageIO
import PDFKit
import Testing
import XCTest
import ZIPFoundation

final class T053PresentationFixtureEvidenceTests: XCTestCase {
    func testArchiveExactPresentationInputForIndependentConsumer() throws {
        let bytes = try T053FormatFixtures.input("pptx")
        try T053FormatFixtures.inspectInput(bytes, format: "pptx")
        let attachment = XCTAttachment(data: bytes, uniformTypeIdentifier: "org.openxmlformats.presentationml.presentation")
        attachment.name = "T053-presentation-" + T053Wire.hash(bytes)
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
@testable import LDUPdf

/// T053 proposals, following T046: current types, real closed decoder, no
/// alternate converter. Admission RED is not conversion/output qualification.
@Suite("T053 conversion contracts")
nonisolated struct ConversionTests {
    @Test func existingEnvelopeRoundTripsBeforeAnyProposal() throws {
        _ = try T053Wire.control()
    }

    @Test(arguments: ["pdf", "docx", "xlsx", "pptx", "png", "jpeg", "tiff", "gif", "rtf", "txt", "html"])
    func selectedLocalImport(format: String) throws {
        let bytes = try T053FormatFixtures.input(format)
        try T053FormatFixtures.inspectInput(bytes, format: format)
        try T053Wire.admit(T053Wire.create(format: format, bytes: bytes))
        // Parser/layout/independent-consumer assertions require the real adapter;
        // the selected-asset reference below does not transfer bytes or authority.
    }

    @Test func blankHasExplicitSizeAndNoImplicitSource() throws {
        try T053Wire.admit(["create": ["inputs": [["kind": "blank", "width": 612, "height": 792]],
                                       "combination": "combined", "targetFormat": "pdf"]])
    }

    @Test(arguments: ["text", "image", "pdf"])
    func explicitClipboardKinds(kind: String) throws {
        let format = kind == "text" ? "txt" : kind == "image" ? "png" : "pdf"
        let bytes = try T053FormatFixtures.input(format)
        try T053FormatFixtures.inspectInput(bytes, format: format)
        try T053Wire.admit(["create": ["inputs": [["kind": "clipboard", "pasteKind": kind,
            "userInitiated": true, "resource": try T053Wire.asset(format: format, bytes: bytes)]],
            "combination": "combined", "targetFormat": "pdf"]])
    }

    @Test(arguments: ["combined", "separate"])
    func chosenInputAndOccurrenceOrder(combination: String) throws {
        let pdf = try T053Wire.asset(format: "pdf", bytes: T053FormatFixtures.input("pdf"))
        let image = try T053Wire.asset(format: "tiff", bytes: T053FormatFixtures.input("tiff"), ordinal: 2)
        let inputs: [[String: Any]] = [
            ["kind": "selectedFile", "resource": image, "frames": [1, 0, 1]],
            ["kind": "selectedFile", "resource": pdf, "selection": try T053Wire.selection([T053Wire.p3, T053Wire.p1, T053Wire.p3])]
        ]
        try T053Wire.admit(["create": ["inputs": inputs, "combination": combination, "targetFormat": "pdf"]])
        // Literal downstream order: TIFF frame 2,1,2 then PDF page 3,1,3;
        // separate outputs keep those two groups. No sort/dedup is allowed.
    }

    @Test func workbookSheetAndCellRangeAreExplicit() throws {
        var input = try T053Wire.selectedInput("xlsx", bytes: T053FormatFixtures.input("xlsx"))
        input["sheets"] = [["ordinal": 1, "range": "B2:C3"]]
        try T053Wire.admit(["create": ["inputs": [input], "combination": "combined", "targetFormat": "pdf"]])
        // Fixture: Selected!B2="T053_SELECTED", C3 cached numeric 42;
        // Other!A1 and Selected!D4 contain EXCLUDED. No formula evaluation.
    }

    // Independent selections: a refusal of DOCX must not hide the other eleven.
    @Test func exportDOCX() throws { try export("docx") }
    @Test func exportXLSX() throws { try export("xlsx") }
    @Test func exportPPTX() throws { try export("pptx") }
    @Test func exportCSV() throws { try export("csv") }
    @Test func exportRTF() throws { try export("rtf") }
    @Test func exportTXT() throws { try export("txt") }
    @Test func exportPNG() throws { try export("png") }
    @Test func exportJPEG() throws { try export("jpeg") }
    @Test func exportTIFF() throws { try export("tiff") }
    @Test func exportGIF() throws { try export("gif") }
    @Test func exportXML() throws { try export("xml") }
    @Test func exportHTML() throws { try export("html") }

    private func export(_ format: String) throws { try T053Wire.admit(T053Wire.export(format)) }

    @Test func formatProfileAndOptionsCannotDisappearOnRoundTrip() throws {
        // Defaults are not permission to silently change explicitly chosen values.
        try T053Wire.admit(T053Wire.export("png", options: ["dpi": 144, "colorProfile": "sRGB",
            "alpha": true, "background": "transparent"]))
    }

    @Test func fidelityConsentIsBoundToSelectionAndLossesNotFileReplacement() throws {
        let baseline = try T053Wire.export("pptx")
        try T053Wire.admit(baseline)
        var payload = try #require(baseline["convert"] as? [String: Any])
        payload["lossReport"] = ["reportID": T053Wire.uuid(70).uuidString,
            "source": try T053Wire.object(T053Wire.binding), "pageIDs": try T053Wire.object([T053Wire.p3, T053Wire.p1]),
            "changed": ["vectors.rasterized", "fonts.substituted"], "removed": ["annotations", "forms", "links", "metadata"]]
        payload["fidelityConsent"] = ["reportID": T053Wire.uuid(70).uuidString,
            "source": try T053Wire.object(T053Wire.binding), "pageIDs": try T053Wire.object([T053Wire.p3, T053Wire.p1]),
            "targetFormat": "pptx", "profile": "editable-reconstruction-v1", "accepted": true]
        let accepted = ["convert": payload]
        let decoded = try T053Wire.admit(accepted)
        #expect(decoded.consentReceipt == nil) // Legacy ReplaceConsentReceipt is NOT fidelity consent.
        #expect(decoded.outputIntent == nil)   // Private candidate admission confers no publication authority.
        for key in ["reportID", "source", "pageIDs", "targetFormat", "profile", "accepted"] {
            var invalid = payload
            var consent = try #require(payload["fidelityConsent"] as? [String: Any])
            consent[key] = key == "accepted" ? false : NSNull()
            invalid["fidelityConsent"] = consent
            try T053Wire.refuse(["convert": invalid], because: "Missing/cancelled fidelity consent: " + key)
        }
        var stale = payload
        var consent = try #require(payload["fidelityConsent"] as? [String: Any])
        consent["source"] = try T053Wire.object(OperationSourceBinding(sessionID: T053Wire.session,
                                                                     revisionID: RevisionID(rawValue: T053Wire.uuid(99))))
        stale["fidelityConsent"] = consent
        try T053Wire.refuse(["convert": stale], because: "Consent for a stale revision")
        let mismatches: [(String, Any)] = [
            ("reportID", T053Wire.uuid(71).uuidString),
            ("pageIDs", try T053Wire.object([T053Wire.p1, T053Wire.p3])),
            ("pageIDs", try T053Wire.object([T053Wire.p3, T053Wire.p2])),
            ("targetFormat", "docx"), ("profile", "raster-v1")
        ]
        let boundConsent = try #require(payload["fidelityConsent"] as? [String: Any])
        for (key, value) in mismatches {
            var mismatched = boundConsent; mismatched[key] = value
            var invalid = payload; invalid["fidelityConsent"] = mismatched
            try T053Wire.refuse(["convert": invalid], because: "Consent is not bound to this " + key)
        }
    }

    @Test(arguments: ["csv", "xml", "doc", "xls", "ppt", "pdfa", "unknown"])
    func unsupportedImportDirectionsAfterSupportedBaseline(format: String) throws {
        try T053Wire.admit(T053Wire.create(format: "txt", bytes: T053FormatFixtures.input("txt")))
        try T053Wire.refuse(T053Wire.create(format: format, bytes: Data("T053".utf8)), because: "Unsupported import " + format)
    }

    @Test func invalidExportSettingsAfterPositiveAdmission() throws {
        let valid = try T053Wire.export("jpeg")
        try T053Wire.admit(valid)
        for (key, bad) in [("targetFormat", "pdfa"), ("targetFormat", "unknown"), ("profile", "guess"),
                           ("selection", NSNull()), ("options", ["dpi": 0]), ("options", ["quality": 1.1]),
                           ("options", ["dpi": -72]), ("options", ["background": "transparent"])] as [(String, Any)] {
            var payload = try #require(valid["convert"] as? [String: Any]); payload[key] = bad
            try T053Wire.refuse(["convert": payload], because: "Invalid explicit " + key)
        }
        var payload = try #require(valid["convert"] as? [String: Any])
        payload["selection"] = try T053Wire.selection([])
        try T053Wire.refuse(["convert": payload], because: "Empty range")

    }

    @Test func selectedPageMembershipUsesExplicitRevisionManifest() throws {
        let manifest = PageManifest(pageIDs: [T053Wire.p1, T053Wire.p2, T053Wire.p3])
        let valid = OrderedPageRange(pageIDs: [T053Wire.p3, T053Wire.p1, T053Wire.p3])
        #expect(try valid.validated(in: manifest).pageIDs == valid.pageIDs)
        let foreign = OrderedPageRange(pageIDs: [PageID(rawValue: T053Wire.uuid(999))])
        #expect(throws: OperationError(code: .revisionConflict)) { try foreign.validated(in: manifest) }
    }

    @Test func incompleteAmbiguousFailedAndCancelledCannotAssertCompleteArtifacts() throws {
        let complete = try T053Wire.conversionReceipt()
        try T053Wire.admitResult(field: "conversionResult", proposal: complete)
        // All following assertions are UNREACHED on the frozen decoder. These
        // are test-owned result proposals, never receipts of real conversion.
        for state in ["needsReview", "failed", "cancelled"] {
            var invalid = complete; invalid["status"] = state; invalid["validationStatus"] = "complete"
            try T053Wire.refuseResult(field: "conversionResult", proposal: invalid)
        }
        for reason in ["ambiguousTable", "missingFormulaCache", "unrenderableObject", "providerUnqualified", "providerUnavailable"] {
            var invalid = complete; invalid["warnings"] = [reason]
            try T053Wire.refuseResult(field: "conversionResult", proposal: invalid)
        }
        for key in ["profile", "qualifiedProviderID", "supportedSubsetID", "artifacts", "selectedPageIDs", "lossReport"] {
            var invalid = complete; invalid.removeValue(forKey: key)
            try T053Wire.refuseResult(field: "conversionResult", proposal: invalid)
        }
    }

    @Test func realFormatFixturesAndHostilePairsAreInputsOnly() throws {
        for format in ["pdf", "docx", "xlsx", "pptx", "png", "jpeg", "tiff", "gif", "rtf", "txt", "html"] {
            let input = try T053FormatFixtures.input(format)
            try T053FormatFixtures.inspectInput(input, format: format)
            #expect(!input.isEmpty)
            #expect(T053Wire.hash(input) != T053Wire.hash(Data(input.prefix(8))))
        }
        // These real hostile bytes are attached to future parser work; asserting
        // their construction is NOT a claim that the product rejected them.
        let pairs = try T053FormatFixtures.hostilePairs()
        for pair in pairs { #expect(pair.good != pair.bad, "Distinct positive/mutant: \(pair.name)") }
    }

    @Test func malformedWireAfterAdmittedImportDoesNotCountBlanketRefusalAsParserCoverage() throws {
        let valid = try T053Wire.create(format: "txt", bytes: T053FormatFixtures.input("txt"))
        try T053Wire.admit(valid)
        for invalid in [["create": NSNull()], ["create": ["inputs": [], "targetFormat": "pdf"]],
                        ["create": ["inputs": "not an array"]], ["create": [:], "convert": [:]]] as [[String: Any]] {
            try T053Wire.refuse(invalid, because: "Malformed create payload")
        }
        let bytes = try T053Wire.bytes(valid)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(OperationRequest.self, from: Data(bytes.dropLast())) }
    }
}

/// Shared by OCRTests in this target. Pure fixture values; never a service,
/// feature registry, alternate decoder, publication receipt or execution port.
nonisolated enum T053Wire {
    static func uuid(_ n: Int) -> UUID { UUID(uuidString: String(format: "53000000-0000-0000-0000-%012d", n))! }
    static let session = SessionID(rawValue: uuid(1)), revision = RevisionID(rawValue: uuid(2))
    static let p1 = PageID(rawValue: uuid(11)), p2 = PageID(rawValue: uuid(12)), p3 = PageID(rawValue: uuid(13))
    static let binding = OperationSourceBinding(sessionID: session, revisionID: revision)
    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    static func object<T: Encodable>(_ value: T) throws -> Any { try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) }
    static func json(_ value: Any) throws -> Data { try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) }

    @discardableResult static func control() throws -> OperationRequest {
        let value = OperationRequest(operationID: uuid(3), sessionID: session, expectedRevisionID: revision,
            command: .extractPages(range: .init(pageIDs: [p3, p1])), idempotencyKey: uuid(4))
        try value.validate()
        let decoded = try JSONDecoder().decode(OperationRequest.self, from: JSONEncoder().encode(value))
        try #require(decoded == value)
        return decoded
    }
    static func bytes(_ command: [String: Any]) throws -> Data {
        let value = try control()
        var root = try #require(object(value) as? [String: Any])
        let original = root.removeValue(forKey: "command")
        try #require(original != nil)
        let envelope = try json(root)
        root["command"] = command
        let encoded = try json(root)
        var check = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        check.removeValue(forKey: "command")
        try #require(json(check) == envelope) // Replace only the real command subtree.
        return encoded
    }
    @discardableResult static func admit(_ command: [String: Any]) throws -> OperationRequest {
        let encoded = try bytes(command)
        let decoded = try JSONDecoder().decode(OperationRequest.self, from: encoded) // Intended current RED.
        try decoded.validate()
        let actualCommand = try json(object(decoded.command)), expectedCommand = try json(command)
        let actualEnvelope = try json(object(decoded))
        try #require(actualCommand == expectedCommand, "No ignored proposal fields")
        try #require(actualEnvelope == encoded, "Identity, revision and envelope preserved")
        return decoded
    }
    static func refuse(_ command: [String: Any], because: String) throws {
        let encoded = try bytes(command) // Outside catch: fixture failure cannot satisfy refusal.
        var refused = false
        do { let value = try JSONDecoder().decode(OperationRequest.self, from: encoded); try value.validate() }
        catch is DecodingError { refused = true }
        catch is OperationError { refused = true }
        #expect(refused, "Product decoder/validator must refuse: \(because)")
    }
    static func selection(_ pages: [PageID]) throws -> [String: Any] {
        ["source": try object(binding), "range": try object(OrderedPageRange(pageIDs: pages))]
    }
    static func asset(format: String, bytes: Data, ordinal: Int = 1) throws -> [String: Any] {
        ["resourceID": uuid(100 + ordinal).uuidString, "format": format, "contentHash": hash(bytes), "byteCount": bytes.count]
    }
    static func selectedInput(_ format: String, bytes: Data) throws -> [String: Any] {
        var value: [String: Any] = ["kind": "selectedFile", "resource": try asset(format: format, bytes: bytes)]
        if format == "pdf" { value["selection"] = try selection([p3, p1]) }
        if ["png", "jpeg", "tiff", "gif"].contains(format) { value["frames"] = format == "tiff" ? [1, 0] : [0] }
        if ["txt", "rtf"].contains(format) {
            value["layout"] = ["encoding": "UTF-8", "font": "Helvetica", "size": 14, "width": 612, "height": 792]
        }
        return value
    }
    static func create(format: String, bytes: Data) throws -> [String: Any] {
        ["create": ["inputs": [try selectedInput(format, bytes: bytes)], "combination": "combined", "targetFormat": "pdf"]]
    }
    static func export(_ format: String, options: [String: Any]? = nil) throws -> [String: Any] {
        let profiles = ["docx": "editable-reconstruction-v1", "xlsx": "typed-cells-v1", "pptx": "editable-reconstruction-v1",
            "csv": "rfc4180-utf8", "rtf": "attributed-text", "txt": "utf8-reading-order", "png": "sRGB-rgba8",
            "jpeg": "sRGB-opaque8", "tiff": "multipage-rgb8", "gif": "static-per-page-indexed8", "xml": "schemaVersion=1", "html": "static-local-assets-v1"]
        let defaults: [String: [String: Any]] = [
            "docx": ["editableText": true, "tables": true, "images": true, "pageBreaks": true],
            "xlsx": ["typedCells": true, "inferFormulas": false], "pptx": ["editableText": true, "rasterOnly": false],
            "csv": ["encoding": "UTF-8", "perTable": true, "formulaPrefixes": "neutralize"],
            "rtf": ["styles": true, "readingOrder": "explicit"], "txt": ["encoding": "UTF-8", "pageSeparator": "\u{000C}", "ocr": false],
            "png": ["dpi": 144, "colorProfile": "sRGB", "alpha": true, "background": "transparent"],
            "jpeg": ["dpi": 144, "colorProfile": "sRGB", "quality": 0.85, "background": "white"],
            "tiff": ["dpi": 144, "colorProfile": "sRGB", "frames": "multipage", "bitDepth": 8],
            "gif": ["dpi": 144, "frames": "separate", "animation": false, "paletteLoss": "review"],
            "xml": ["schemaVersion": 1, "finiteCoordinates": true], "html": ["assets": "local", "scripts": false, "remoteResources": false]]
        return ["convert": ["selection": try selection([p3, p1]), "targetFormat": format,
            "profile": try #require(profiles[format]), "options": options ?? defaults[format] ?? [:]]]
    }
    static func conversionReceipt() throws -> [String: Any] {
        ["format": "txt", "version": 1, "profile": "utf8-reading-order", "qualifiedProviderID": "T053-test-only-provider",
         "supportedSubsetID": "T053-test-only-subset", "source": try object(binding), "selectedPageIDs": try object([p3, p1]),
         "status": "complete", "validationStatus": "complete", "warnings": [],
         "lossReport": ["changed": [], "removed": []],
         "artifacts": [["artifactID": uuid(80).uuidString, "contentHash": hash(Data("T053_C\u{000C}T053_A".utf8)),
                        "byteCount": 13, "mediaType": "text/plain"]]]
    }
    private static func resultRoot() throws -> [String: Any] {
        let value = EditingMutationResult(sessionID: session, delta: EditDelta(schemaVersion: 1,
            baseRevisionID: revision, newRevisionID: RevisionID(rawValue: uuid(5)), affectedPageIDs: [p3, p1],
            affectedResourceIDs: [], undoRevisionID: revision,
            preservationReport: PreservationReport(preserved: [.text, .images, .annotations, .forms, .links, .metadata, .permissions], lost: []), warnings: []))
        let decoded = try JSONDecoder().decode(EditingMutationResult.self, from: JSONEncoder().encode(value))
        try decoded.delta.validate()
        let root = try #require(object(value) as? [String: Any])
        let roundTrip = try json(object(decoded)), expected = try json(root)
        try #require(roundTrip == expected)
        return root
    }
    static func admitResult(field: String, proposal: [String: Any]) throws {
        var root = try resultRoot(); root[field] = proposal
        let value = try JSONDecoder().decode(EditingMutationResult.self, from: json(root))
        try value.delta.validate()
        let roundTrip = try json(object(value)), expected = try json(root)
        try #require(roundTrip == expected, "Result fields may not be ignored")
    }
    static func refuseResult(field: String, proposal: [String: Any]) throws {
        var root = try resultRoot(); root[field] = proposal
        let data = try json(root)
        var refused = false
        do { let value = try JSONDecoder().decode(EditingMutationResult.self, from: data); try value.delta.validate() }
        catch is DecodingError { refused = true }
        catch is OperationError { refused = true }
        #expect(refused, "Contradictory/incomplete result must refuse")
    }
}

/// Bounded real INPUTS. Pattern researched in T018 OOXMLFixtures (in-memory
/// ZIPFoundation) and T046 raw PDFs. No shell, downloaded asset or new dependency.
nonisolated enum T053FormatFixtures {
    static func input(_ format: String) throws -> Data {
        switch format {
        case "pdf": return pdf(["T053_A", "T053_EXCLUDED", "T053_C"])
        case "txt": return Data("Café T053_TEXT\nSecond line".utf8)
        case "rtf": return Data("{\\rtf1\\ansi\\deff0{\\fonttbl{\\f0 Helvetica;}}\\f0\\fs28 T053_RTF \\b bold\\b0\\par Second line}".utf8)
        case "html": return Data("<!doctype html><html><head><meta charset=\"utf-8\"></head><body><p>Café T053_HTML</p><p>Second line</p></body></html>".utf8)
        case "png", "jpeg", "tiff", "gif": return try raster(format)
        case "docx", "xlsx", "pptx": return try office(format)
        default: throw FixtureError.format
        }
    }
    enum FixtureError: Error { case format }
    static func pdf(_ labels: [String]) -> Data {
        var objects = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Count \(labels.count) /Kids [\(labels.indices.map { "\(4 + $0 * 2) 0 R" }.joined(separator: " "))] >>",
                       "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"]
        for (index, text) in labels.enumerated() {
            let stream = "BT /F1 18 Tf 72 700 Td (\(text)) Tj ET\n"
            objects.append("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 3 0 R >> >> /Contents \(5 + index * 2) 0 R >>")
            objects.append("<< /Length \(stream.utf8.count) >>\nstream\n\(stream)endstream")
        }
        var data = Data("%PDF-1.4\n".utf8), offsets: [Int] = []
        for (i, body) in objects.enumerated() { offsets.append(data.count); data.append(Data("\(i + 1) 0 obj\n\(body)\nendobj\n".utf8)) }
        let xref = data.count
        data.append(Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8))
        for offset in offsets { data.append(Data(String(format: "%010ld 00000 n \n", offset).utf8)) }
        data.append(Data("trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return data
    }
    static func raster(_ format: String) throws -> Data {
        let context = try #require(CGContext(data: nil, width: 16, height: 12, bitsPerComponent: 8, bytesPerRow: 64,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let data = NSMutableData(), count = format == "tiff" ? 2 : 1
        let type = ["png": "public.png", "jpeg": "public.jpeg", "tiff": "public.tiff", "gif": "com.compuserve.gif"][format]!
        let dest = try #require(CGImageDestinationCreateWithData(data, type as CFString, count, nil))
        for i in 0..<count {
            context.setFillColor(CGColor(red: i == 0 ? 1 : 0, green: 0, blue: i == 0 ? 0 : 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 16, height: 12))
            CGImageDestinationAddImage(dest, try #require(context.makeImage()), nil)
        }
        try #require(CGImageDestinationFinalize(dest)); return data as Data
    }
    static func zip(_ parts: [(String, Data)]) throws -> Data {
        let archive = try Archive(data: Data(), accessMode: .create)
        for (name, data) in parts {
            try archive.addEntry(with: name, type: .file, uncompressedSize: Int64(data.count), compressionMethod: .none) { position, size in
                data.subdata(in: Int(position)..<min(Int(position) + size, data.count))
            }
        }
        return try #require(archive.data)
    }
    static func office(_ format: String) throws -> Data {
        let rel = "http://schemas.openxmlformats.org/package/2006/relationships"
        let officeRel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        let main: String, mime: String, body: String
        var extra: [(String, Data)] = []
        switch format {
        case "docx":
            main = "word/document.xml"; mime = "wordprocessingml.document.main"
            body = "<w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:body><w:p><w:r><w:rPr><w:b/></w:rPr><w:t>T053_WORD</w:t></w:r></w:p><w:sectPr><w:pgSz w:w=\"12240\" w:h=\"15840\"/></w:sectPr></w:body></w:document>"
        case "xlsx":
            main = "xl/workbook.xml"; mime = "spreadsheetml.sheet.main"
            let s = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
            body = "<workbook xmlns=\"\(s)\" xmlns:r=\"\(officeRel)\"><sheets><sheet name=\"Other\" sheetId=\"1\" r:id=\"s1\"/><sheet name=\"Selected\" sheetId=\"2\" r:id=\"s2\"/></sheets></workbook>"
            extra = [("xl/_rels/workbook.xml.rels", Data("<Relationships xmlns=\"\(rel)\"><Relationship Id=\"s1\" Type=\"\(officeRel)/worksheet\" Target=\"worksheets/sheet1.xml\"/><Relationship Id=\"s2\" Type=\"\(officeRel)/worksheet\" Target=\"worksheets/sheet2.xml\"/></Relationships>".utf8)),
                ("xl/worksheets/sheet1.xml", Data("<worksheet xmlns=\"\(s)\"><sheetData><row r=\"1\"><c r=\"A1\" t=\"inlineStr\"><is><t>EXCLUDED</t></is></c></row></sheetData></worksheet>".utf8)),
                ("xl/worksheets/sheet2.xml", Data("<worksheet xmlns=\"\(s)\"><sheetData><row r=\"2\"><c r=\"B2\" t=\"inlineStr\"><is><t>T053_SELECTED</t></is></c></row><row r=\"3\"><c r=\"C3\"><f>SUM(40,2)</f><v>42</v></c></row><row r=\"4\"><c r=\"D4\" t=\"inlineStr\"><is><t>EXCLUDED</t></is></c></row></sheetData></worksheet>".utf8))]
        case "pptx":
            main = "ppt/presentation.xml"; mime = "presentationml.presentation.main"
            let p = "http://schemas.openxmlformats.org/presentationml/2006/main", a = "http://schemas.openxmlformats.org/drawingml/2006/main"
            body = "<p:presentation xmlns:p=\"\(p)\" xmlns:r=\"\(officeRel)\"><p:sldIdLst><p:sldId id=\"256\" r:id=\"s1\"/></p:sldIdLst><p:sldSz cx=\"7772400\" cy=\"10058400\"/><p:notesSz cx=\"6858000\" cy=\"9144000\"/></p:presentation>"
            extra = [("ppt/_rels/presentation.xml.rels", Data("<Relationships xmlns=\"\(rel)\"><Relationship Id=\"s1\" Type=\"\(officeRel)/slide\" Target=\"slides/slide1.xml\"/></Relationships>".utf8)),
                ("ppt/slides/slide1.xml", Data("<p:sld xmlns:p=\"\(p)\" xmlns:a=\"\(a)\"><p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/><p:sp><p:nvSpPr><p:cNvPr id=\"2\" name=\"Text\"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr><a:xfrm><a:off x=\"914400\" y=\"914400\"/><a:ext cx=\"3657600\" cy=\"914400\"/></a:xfrm></p:spPr><p:txBody><a:bodyPr/><a:lstStyle/><a:p><a:r><a:t>T053_SLIDE</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:sld>".utf8))]
        default: throw FixtureError.format
        }
        let overrides = extra.filter { !$0.0.hasSuffix(".rels") }.map { name, _ in
            let type = format == "xlsx" ? "spreadsheetml.worksheet" : "presentationml.slide"
            return "<Override PartName=\"/\(name)\" ContentType=\"application/vnd.openxmlformats-officedocument.\(type)+xml\"/>"
        }.joined()
        return try zip([("[Content_Types].xml", Data("<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/\(main)\" ContentType=\"application/vnd.openxmlformats-officedocument.\(mime)+xml\"/>\(overrides)</Types>".utf8)),
            ("_rels/.rels", Data("<Relationships xmlns=\"\(rel)\"><Relationship Id=\"main\" Type=\"\(officeRel)/officeDocument\" Target=\"\(main)\"/></Relationships>".utf8)), (main, Data(body.utf8))] + extra)
    }
    static func inspectInput(_ bytes: Data, format: String) throws {
        if format == "pdf" { try #require(PDFDocument(data: bytes)?.pageCount == 3) }
        else if ["png", "jpeg", "tiff", "gif"].contains(format) {
            let source = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
            try #require(CGImageSourceGetCount(source) == (format == "tiff" ? 2 : 1))
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            try #require(image.width == 16 && image.height == 12)
        } else if ["docx", "xlsx", "pptx"].contains(format) {
            let archive = try Archive(data: bytes, accessMode: .read)
            try #require(archive["[Content_Types].xml"] != nil && archive["_rels/.rels"] != nil)
            for entry in archive where entry.path.hasSuffix(".xml") || entry.path.hasSuffix(".rels") {
                var xml = Data(); _ = try archive.extract(entry) { xml.append($0) }
                let document = try XMLDocument(data: xml, options: [.nodeLoadExternalEntitiesNever])
                if entry.path == "ppt/presentation.xml" {
                    let sizes = try document.nodes(forXPath: "/*[local-name()='presentation']/*[local-name()='notesSz']")
                    try #require(sizes.count == 1)
                }
            }
        } else { try #require(String(data: bytes, encoding: .utf8) != nil) }
    }
    static func hostilePairs() throws -> [(name: String, good: Data, bad: Data)] {
        let html = try input("html"), workbook = try input("xlsx")
        return [("truncated ZIP", workbook, Data(workbook.prefix(8))),
            ("traversal ZIP", try input("docx"), try zip([("../escape.xml", Data("x".utf8))])),
            ("external HTML resource", html, Data("<img src=\"https://invalid.example/a.png\">".utf8)),
            ("sibling HTML resource", html, Data("<img src=\"../unselected.png\">".utf8)),
            ("DTD/entity", html, Data("<!DOCTYPE html [<!ENTITY x SYSTEM 'file:///unselected'>]><html>&x;</html>".utf8)),
            ("signature disagrees with suffix", try input("png"), Data("not PNG".utf8)),
            ("invalid UTF8", try input("txt"), Data([0xC3, 0x28]))]
    }
}
