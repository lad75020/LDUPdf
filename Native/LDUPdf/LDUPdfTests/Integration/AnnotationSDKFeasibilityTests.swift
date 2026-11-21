#if DEBUG
import AppKit
import CoreGraphics
import CryptoKit
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// T041 tranche1: primitive public-SDK diagnostics, never worker qualification.
/// Actual candidate bytes are inspected unchanged. No AP synthesis or repair.
@MainActor final class AnnotationSDKFeasibilityTests: XCTestCase {
    func testNativeHighlightAndNoteStoredAppearanceReadback() async throws {
        let receipts = await T041SDKProbe.runCases()
        try retain(receipts, suite: "appearance")
        XCTAssertEqual(receipts.count, 4)
        for receipt in receipts {
            let label = receipt.caseID
            XCTAssertNil(receipt.error, label)
            XCTAssertNotNil(receipt.candidate, label)
            XCTAssertEqual(receipt.after["cg.pageCount"], "2", label)
            XCTAssertEqual(receipt.after["kit.pageCount"], "2", label)
            for key in ["page.1.media", "page.1.crop", "page.1.rotation",
                        "page.2.media", "page.2.crop", "page.2.rotation",
                        "kit.page.1.text", "kit.page.2.text", "kit.page.2.crop", "kit.page.2.rotation"] {
                XCTAssertNotNil(receipt.before[key], "\(label): baseline \(key)")
                XCTAssertEqual(receipt.after[key], receipt.before[key], "\(label): \(key)")
            }
            XCTAssertEqual(receipt.after["target.count"], "1", label)
            XCTAssertEqual(receipt.after["target.subtype"], receipt.kind == "highlight" ? "Highlight" : "Text", label)
            XCTAssertEqual(receipt.after["target.contents"], "T041 \(receipt.kind) contents", label)
            XCTAssertEqual(receipt.after["target.author"], "T041 synthetic reviewer", label)
            XCTAssertEqual(receipt.after["target.rect"], receipt.kind == "highlight" ? "40,180,140,200" : "160,240,180,260", label)
            XCTAssertEqual(receipt.after["kit.target.count"], "1", label)
            XCTAssertEqual(receipt.after["kit.target.contents"], "T041 \(receipt.kind) contents", label)
            XCTAssertEqual(receipt.after["kit.target.author"], "T041 synthetic reviewer", label)
            XCTAssertEqual(receipt.after["kit.target.subtype"], receipt.kind == "highlight" ? "Highlight" : "Text", label)
            XCTAssertEqual(receipt.after["kit.target.bounds"], receipt.kind == "highlight" ? "40,180,140,200" : "160,240,180,260", label)
            if receipt.kind == "highlight" {
                XCTAssertEqual(receipt.after["target.quads"], "40,200,140,200,40,180,140,180", label)
                XCTAssertEqual(receipt.after["kit.target.quads"], "0,20,100,20,0,0,100,0", label)
            }
            XCTAssertEqual(receipt.after["target.ap.normalStream"], "present", label)
            XCTAssertGreaterThan(Int(receipt.after["target.ap.decodedLength"] ?? "0") ?? 0, 0, label)
            XCTAssertEqual(receipt.after["target.ap.validBBox"], "true", label)
            XCTAssertEqual(receipt.after["target.ap.resourcesPresent"], "true", label)
        }
    }

    func testNativeHighlightAndNoteStrictUnrelatedPreservation() async throws {
        let receipts = await T041SDKProbe.runCases()
        try retain(receipts, suite: "preservation")
        XCTAssertEqual(receipts.count, 4)
        for receipt in receipts {
            XCTAssertNil(receipt.error, receipt.caseID)
            XCTAssertNotNil(receipt.candidate, receipt.caseID)
            XCTAssertFalse(receipt.before.isEmpty, receipt.caseID)
            XCTAssertEqual(receipt.before["unselected.decodedStream"], T041SDKProbe.untouchedContent, receipt.caseID)
            XCTAssertEqual(receipt.before["ids"], T041SDKProbe.originalIDs, receipt.caseID)
            XCTAssertEqual(receipt.before["info.presence"], receipt.caseID.contains("InfoAbsent") ? "absent" : "present", receipt.caseID)
            // Each criterion asserts separately; the first changed Info key must
            // not hide ID/resource/decoded-stream results or remaining cases.
            for key in Set(receipt.before.keys).union(receipt.after.keys).sorted()
                where T041SDKProbe.isPreservationKey(key) {
                XCTAssertEqual(receipt.after[key], receipt.before[key], "\(receipt.caseID): \(key)")
            }
            XCTAssertEqual(receipt.encodedStreamStatus, "UNMEASURED", receipt.caseID)
        }
    }

    func testIndependentLiteralPreservationOracleControls() async throws {
        let controls = await T041SDKProbe.controls()
        try retain(controls, suite: "oracle-controls")
        XCTAssertEqual(controls.count, 8)
        for control in controls {
            XCTAssertNil(control.error, control.caseID)
            XCTAssertNotNil(control.candidate, control.caseID)
            XCTAssertEqual(control.before["cg.pageCount"], "2", control.caseID)
            XCTAssertEqual(control.after["cg.pageCount"], "2", control.caseID)
            XCTAssertEqual(control.before["kit.page.1.text"]?.contains("T041 untouched page"), true, control.caseID)
            XCTAssertEqual(control.after["kit.page.2.text"]?.contains("T041 anchor text"), true, control.caseID)
            XCTAssertEqual(control.before["page.2.rotation"], "90", control.caseID)
            XCTAssertEqual(control.before["page.2.crop"], "10,20,290,380", control.caseID)
            XCTAssertEqual(control.before["ids"], T041SDKProbe.originalIDs, control.caseID)
            let changed = Set(control.before.keys).union(control.after.keys).filter {
                T041SDKProbe.isPreservationKey($0) && control.before[$0] != control.after[$0]
            }.sorted()
            XCTAssertEqual(changed, control.expectedChangedKeys, control.caseID)
            XCTAssertEqual(control.before["info.presence"], control.caseID.contains("Absent") ? "absent" : "present", control.caseID)
            if control.caseID.contains("Present") {
                XCTAssertEqual(control.before["info.keyCount"], "7", control.caseID)
                XCTAssertEqual(control.before["info.Producer"], T041SDKProbe.stringProjection("T041 literal producer"), control.caseID)
                XCTAssertEqual(control.before["info.T041Private"], T041SDKProbe.stringProjection("private-canary"), control.caseID)
            }
        }
    }

    private func retain(_ receipts: [T041SDKReceipt], suite: String) throws {
        // All cases have finished before assertions. Retain exact bytes even
        // when independent inspection or a later assertion reports failure.
        for receipt in receipts {
            let prefix = "T041-\(suite)-\(receipt.caseID)"
            attach(receipt.input, name: "\(prefix)-input.pdf", type: "com.adobe.pdf")
            if let candidate = receipt.candidate {
                attach(candidate, name: "\(prefix)-candidate.pdf", type: "com.adobe.pdf")
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            attach(try encoder.encode(receipt), name: "\(prefix)-observations.json", type: "public.json")
        }
    }

    private func attach(_ data: Data, name: String, type: String) {
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: type)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

private nonisolated struct T041SDKReceipt: Encodable, Sendable {
    let caseID: String
    let kind: String
    let input: Data
    var candidate: Data?
    var before: [String: String] = [:]
    var after: [String: String] = [:]
    var error: String?
    var expectedChangedKeys: [String] = []
    var inputSHA256: String { T041SDKProbe.hash(input) }
    var candidateSHA256: String? { candidate.map(T041SDKProbe.hash) }
    let encodedStreamStatus = "UNMEASURED"

    // Data belongs in separate PDF attachments, not duplicated in JSON.
    enum CodingKeys: String, CodingKey {
        case caseID, kind, before, after, error, expectedChangedKeys
        case inputSHA256, candidateSHA256, candidateProduced, encodedStreamStatus
        case scope, sdkCalls, osVersion
        case literalEncodedCanarySHA256, literalDecodedCanarySHA256
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(caseID, forKey: .caseID)
        try c.encode(kind, forKey: .kind)
        try c.encode(before, forKey: .before)
        try c.encode(after, forKey: .after)
        try c.encodeIfPresent(error, forKey: .error)
        try c.encode(expectedChangedKeys, forKey: .expectedChangedKeys)
        try c.encode(inputSHA256, forKey: .inputSHA256)
        try c.encodeIfPresent(candidateSHA256, forKey: .candidateSHA256)
        try c.encode(candidate != nil, forKey: .candidateProduced)
        try c.encode(encodedStreamStatus, forKey: .encodedStreamStatus)
        try c.encode(T041SDKProbe.hash(Data(T041SDKProbe.encodedCanary.utf8)), forKey: .literalEncodedCanarySHA256)
        try c.encode(T041SDKProbe.hash(Data(T041SDKProbe.untouchedContent.utf8)), forKey: .literalDecodedCanarySHA256)
        try c.encode("primitive SDK only; no worker/runtime/renderer qualification", forKey: .scope)
        try c.encode(kind == "control" ? "independent literal PDF construction; CGPDFDocument/PDFDocument inspection" :
            "PDFDocument(data:); PDFAnnotation(bounds:forType:withProperties:); quadrilateralPoints (highlight); contents; userName; color; setValue(name); PDFPage.addAnnotation; documentAttributes unchanged reassignment; dataRepresentation(); independent CGPDFDocument and PDFDocument(data:) reopen", forKey: .sdkCalls)
        try c.encode(ProcessInfo.processInfo.operatingSystemVersionString, forKey: .osVersion)
    }
}

private nonisolated enum T041SDKProbe {
    enum Failure: Error { case input, save, inspection, unsupportedProjection }
    static let firstID = "00112233445566778899aabbccddeeff"
    static let secondID = "ffeeddccbbaa99887766554433221100"
    static let originalIDs = firstID + "," + secondID
    static let untouchedContent = "BT /FKeep 14 Tf 30 330 Td (T041 untouched page) Tj ET\n% T041 decoded stream canary\n"
    static let selectedContent = "BT /FKeep 14 Tf 40 190 Td (T041 anchor text) Tj ET\n"
    static var encodedCanary: String {
        Data(untouchedContent.utf8).map { String(format: "%02X", $0) }.joined() + ">\n"
    }

    static func hash(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
    static func isPreservationKey(_ key: String) -> Bool {
        key.hasPrefix("info.") || key == "ids" || key.hasPrefix("unselected.") ||
            (key.hasPrefix("page.") && [".media", ".crop", ".rotation"].contains(where: key.hasSuffix)) ||
            key.hasPrefix("kit.page.") || key == "cg.pageCount" || key == "kit.pageCount"
    }

    @concurrent static func runCases() async -> [T041SDKReceipt] {
        var receipts = [T041SDKReceipt]()
        for info in [false, true] {
            for kind in ["highlight", "note"] {
                let id = "metadataInfo\(info ? "Present" : "Absent")-\(kind)"
                let source = literalPDF(info: info)
                var receipt = T041SDKReceipt(caseID: id, kind: kind, input: source)
                do {
                    receipt.before = inspect(source, target: id)
                    guard receipt.before["inspection.error"] == nil else { throw Failure.inspection }
                    guard let document = PDFDocument(data: source), let page = document.page(at: 1) else { throw Failure.input }
                    let attributes = document.documentAttributes
                    let rect = kind == "highlight" ? CGRect(x: 40, y: 180, width: 100, height: 20) : CGRect(x: 160, y: 240, width: 20, height: 20)
                    let annotation = PDFAnnotation(bounds: rect, forType: kind == "highlight" ? .highlight : .text, withProperties: nil)
                    if kind == "highlight" {
                        // Public PDFKit quads are relative to annotation origin;
                        // the independent saved /QuadPoints are page-space.
                        annotation.quadrilateralPoints = [CGPoint(x: 0, y: 20), CGPoint(x: 100, y: 20), .zero, CGPoint(x: 100, y: 0)].map { NSValue(point: $0) }
                    }
                    annotation.color = .yellow
                    annotation.contents = "T041 \(kind) contents"
                    annotation.userName = "T041 synthetic reviewer"
                    annotation.setValue(id, forAnnotationKey: .name)
                    page.addAnnotation(annotation)
                    // Smallest metadata-preparation route: original API value
                    // assigned unchanged. No Producer/date/default injection.
                    document.documentAttributes = attributes
                    guard let candidate = document.dataRepresentation() else { throw Failure.save }
                    receipt.candidate = candidate
                    receipt.after = inspect(candidate, target: id)
                    if let error = receipt.after["inspection.error"] { receipt.error = error }
                } catch { receipt.error = String(describing: error) }
                receipts.append(receipt)
            }
        }
        return receipts
    }

    @concurrent static func controls() async -> [T041SDKReceipt] {
        var result = [T041SDKReceipt]()
        for info in [false, true] {
            let variants: [(String, Data, [String])] = [
                ("positive", literalPDF(info: info, comment: "% independently rebuilt positive\n"), []),
                ("changedFirstID", literalPDF(info: info, firstID: "10112233445566778899aabbccddeeff"), ["ids"]),
                ("changedSecondID", literalPDF(info: info, secondID: "0feeddccbbaa99887766554433221100"), ["ids"])
            ] + (info ? [("changedInfo", literalPDF(info: true, title: "changed title"), ["info.Title"])] :
                [("addedInfo", literalPDF(info: true), ["info.Author", "info.Creator", "info.Keywords", "info.Producer", "info.Subject", "info.T041Private", "info.Title", "info.keyCount", "info.presence"])])
            for (name, candidate, expected) in variants {
                var receipt = T041SDKReceipt(caseID: "oracleInfo\(info ? "Present" : "Absent")-\(name)", kind: "control", input: literalPDF(info: info), candidate: candidate)
                receipt.expectedChangedKeys = expected
                receipt.before = inspect(receipt.input, target: "none")
                receipt.after = inspect(candidate, target: "none")
                receipt.error = receipt.before["inspection.error"] ?? receipt.after["inspection.error"]
                result.append(receipt)
            }
        }
        return result
    }

    /// Owned classic-xref source, never produced by PDFKit. ASCIIHexDecode
    /// makes encoded and decoded page-one canaries explicitly distinct.
    static func literalPDF(info: Bool, title: String = "T041 literal title", firstID: String = T041SDKProbe.firstID, secondID: String = T041SDKProbe.secondID, comment: String = "") -> Data {
        var objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Resources << /Font << /FKeep 5 0 R /FUnused 6 0 R >> >> /Contents 7 0 R >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /CropBox [10 20 290 380] /Rotate 90 /Resources << /Font << /FKeep 5 0 R >> >> /Contents 8 0 R >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Courier /Encoding /WinAnsiEncoding /T041Canary (unused-resource) >>",
            stream(encodedCanary, extra: "/Filter /ASCIIHexDecode"), stream(selectedContent)
        ]
        if info { objects.append("<< /Title (\(title)) /Author (T041 literal author) /Subject (T041 literal subject) /Keywords (T041,canary) /Producer (T041 literal producer) /Creator (T041 literal creator) /T041Private (private-canary) >>") }
        var bytes = Data("%PDF-1.4\n\(comment)".utf8), offsets = [Int]()
        for (index, object) in objects.enumerated() {
            offsets.append(bytes.count)
            bytes.append(Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8))
        }
        let xref = bytes.count
        bytes.append(Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8))
        for offset in offsets { bytes.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        bytes.append(Data("trailer\n<< /Size \(objects.count + 1) /Root 1 0 R \(info ? "/Info 9 0 R " : "")/ID [<\(firstID)> <\(secondID)>] >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return bytes
    }
    static func stream(_ payload: String, extra: String = "") -> String {
        "<< /Length \(payload.utf8.count) \(extra) >>\nstream\n\(payload)endstream"
    }

    /// Independent reopen of exact data, never PDFDocument.documentRef.
    static func inspect(_ bytes: Data, target: String) -> [String: String] {
        var out = [String: String]()
        do { try inspectNative(bytes, target: target, into: &out) }
        catch { out["inspection.error"] = String(describing: error) }
        return out
    }

    static func inspectNative(_ bytes: Data, target: String, into out: inout [String: String]) throws {
        guard let provider = CGDataProvider(data: bytes as CFData), let cg = CGPDFDocument(provider),
              let kit = PDFDocument(data: bytes) else { throw Failure.inspection }
        out = ["cg.pageCount": String(cg.numberOfPages), "kit.pageCount": String(kit.pageCount),
                   "info.presence": cg.info == nil ? "absent" : "present", "target.count": "0", "kit.target.count": "0"]
        if let info = cg.info {
            out["info.keyCount"] = String(CGPDFDictionaryGetCount(info))
            for (key, value) in try entries(info) { out["info.\(key)"] = try projection(value, depth: 0) }
        }
        out["ids"] = try identifiers(cg.fileIdentifier)
        guard cg.numberOfPages == 2, kit.pageCount == 2 else { throw Failure.inspection }
        for ordinal in 1...2 {
            guard let page = cg.page(at: ordinal), let dictionary = page.dictionary,
                  let kp = kit.page(at: ordinal - 1) else { throw Failure.inspection }
            let prefix = "page.\(ordinal)"
            out["\(prefix).media"] = rect(page.getBoxRect(.mediaBox))
            out["\(prefix).crop"] = rect(page.getBoxRect(.cropBox))
            out["\(prefix).rotation"] = String(page.rotationAngle)
            out["kit.page.\(ordinal).text"] = kp.string ?? ""
            out["kit.page.\(ordinal).crop"] = rect(kp.bounds(for: .cropBox))
            out["kit.page.\(ordinal).rotation"] = String(kp.rotation)
            if ordinal == 1 {
                guard let resources = dictionaryValue(dictionary, "Resources") else { throw Failure.inspection }
                out["unselected.resources"] = try dictionaryProjection(resources, depth: 0)
                var content: CGPDFStreamRef?
                guard CGPDFDictionaryGetStream(dictionary, "Contents", &content), let content else { throw Failure.inspection }
                let decoded = try streamData(content)
                out["unselected.decodedStreamSHA256"] = hash(decoded)
                out["unselected.decodedStream"] = String(decoding: decoded, as: UTF8.self)
            }
            if let annotations = array(dictionary, "Annots") {
                out["\(prefix).annotationCount"] = String(CGPDFArrayGetCount(annotations))
                var inventory = [String]()
                var targetCount = 0
                for i in 0..<CGPDFArrayGetCount(annotations) {
                    var annotation: CGPDFDictionaryRef?
                    guard CGPDFArrayGetDictionary(annotations, i, &annotation), let annotation else { throw Failure.inspection }
                    inventory.append("\(name(annotation, "Subtype") ?? "missing"):\(text(annotation, "NM") ?? "unnamed")")
                    guard text(annotation, "NM") == target else { continue }
                    targetCount += 1
                    out["target.subtype"] = name(annotation, "Subtype")
                    out["target.contents"] = text(annotation, "Contents")
                    out["target.author"] = text(annotation, "T")
                    out["target.rect"] = try numbers(array(annotation, "Rect"))
                    if let quads = array(annotation, "QuadPoints") { out["target.quads"] = try numbers(quads) }
                    if let ap = dictionaryValue(annotation, "AP") {
                        var normal: CGPDFStreamRef?
                        if CGPDFDictionaryGetStream(ap, "N", &normal), let normal, let d = CGPDFStreamGetDictionary(normal) {
                            let decoded = try streamData(normal)
                            out["target.ap.normalStream"] = "present"
                            out["target.ap.decodedLength"] = String(decoded.count)
                            out["target.ap.decodedSHA256"] = hash(decoded)
                            let box = try numberValues(array(d, "BBox"))
                            out["target.ap.bbox"] = box.map(number).joined(separator: ",")
                            out["target.ap.validBBox"] = String(box.count == 4 && box[2] > box[0] && box[3] > box[1])
                            if let resources = dictionaryValue(d, "Resources") {
                                out["target.ap.resourcesPresent"] = "true"
                                out["target.ap.resources"] = try dictionaryProjection(resources, depth: 0)
                            }
                        }
                    }
                }
                out["\(prefix).annotationInventory"] = inventory.joined(separator: ";")
                if ordinal == 2 { out["target.count"] = String(targetCount) }
            }
            let native = kp.annotations.filter { ($0.value(forAnnotationKey: .name) as? String) == target }
            if ordinal == 2 { out["kit.target.count"] = String(native.count) }
            if let annotation = native.first {
                out["kit.target.bounds"] = rect(annotation.bounds)
                out["kit.target.contents"] = annotation.contents
                out["kit.target.author"] = annotation.userName
                out["kit.target.subtype"] = annotation.type
                out["kit.target.quads"] = annotation.quadrilateralPoints?.flatMap { [Double($0.pointValue.x), Double($0.pointValue.y)] }.map(number).joined(separator: ",")
            }
        }
    }

    static func identifiers(_ array: CGPDFArrayRef?) throws -> String {
        guard let array, CGPDFArrayGetCount(array) == 2 else { return "missing-or-invalid" }
        return try (0..<2).map { i in
            var string: CGPDFStringRef?
            guard CGPDFArrayGetString(array, i, &string), let string else { throw Failure.inspection }
            return hex(string)
        }.joined(separator: ",")
    }
    static func hex(_ string: CGPDFStringRef) -> String {
        guard let pointer = CGPDFStringGetBytePtr(string) else { return "" }
        return Data(bytes: pointer, count: CGPDFStringGetLength(string)).map { String(format: "%02x", $0) }.joined()
    }
    static func stringProjection(_ string: String) -> String {
        "string:" + Data(string.utf8).map { String(format: "%02x", $0) }.joined()
    }
    static func number(_ value: Double) -> String { String(format: "%.12g", value) }
    static func rect(_ r: CGRect) -> String { [r.minX, r.minY, r.maxX, r.maxY].map { number(Double($0)) }.joined(separator: ",") }
    static func numberValues(_ array: CGPDFArrayRef?) throws -> [Double] {
        guard let array, CGPDFArrayGetCount(array) <= 64 else { throw Failure.inspection }
        return try (0..<CGPDFArrayGetCount(array)).map { i in
            var value: CGPDFReal = 0
            guard CGPDFArrayGetNumber(array, i, &value), value.isFinite else { throw Failure.inspection }
            return Double(value)
        }
    }
    static func numbers(_ array: CGPDFArrayRef?) throws -> String { try numberValues(array).map(number).joined(separator: ",") }
    static func array(_ d: CGPDFDictionaryRef, _ key: String) -> CGPDFArrayRef? {
        var value: CGPDFArrayRef?; key.withCString { _ = CGPDFDictionaryGetArray(d, $0, &value) }; return value
    }
    static func dictionaryValue(_ d: CGPDFDictionaryRef, _ key: String) -> CGPDFDictionaryRef? {
        var value: CGPDFDictionaryRef?; key.withCString { _ = CGPDFDictionaryGetDictionary(d, $0, &value) }; return value
    }
    static func text(_ d: CGPDFDictionaryRef, _ key: String) -> String? {
        var value: CGPDFStringRef?
        guard key.withCString({ CGPDFDictionaryGetString(d, $0, &value) }), let value else { return nil }
        return CGPDFStringCopyTextString(value) as String?
    }
    static func name(_ d: CGPDFDictionaryRef, _ key: String) -> String? {
        var value: UnsafePointer<CChar>?
        guard key.withCString({ CGPDFDictionaryGetName(d, $0, &value) }), let value else { return nil }
        return String(cString: value)
    }
    static func streamData(_ stream: CGPDFStreamRef) throws -> Data {
        var format = CGPDFDataFormat.raw
        guard let data = CGPDFStreamCopyData(stream, &format), format == .raw else { throw Failure.inspection }
        // .raw here means decoded non-image data, NOT encoded PDF stream bytes.
        return data as Data
    }

    // Small bounded semantic CG projection for literal Info/resources and AP
    // resource observations. Unsupported types fail; no generic PDF parser.
    private nonisolated final class DictionaryEntries {
        var values: [String: CGPDFObjectRef] = [:]
    }
    static func entries(_ dictionary: CGPDFDictionaryRef) throws -> [String: CGPDFObjectRef] {
        guard CGPDFDictionaryGetCount(dictionary) <= 128 else { throw Failure.unsupportedProjection }
        let collector = DictionaryEntries()
        CGPDFDictionaryApplyFunction(dictionary, { key, object, context in
            guard let context else { return }
            let collector = Unmanaged<DictionaryEntries>.fromOpaque(context).takeUnretainedValue()
            collector.values[String(cString: key)] = object
        }, Unmanaged.passUnretained(collector).toOpaque())
        return collector.values
    }
    static func dictionaryProjection(_ dictionary: CGPDFDictionaryRef, depth: Int) throws -> String {
        guard depth < 8 else { throw Failure.unsupportedProjection }
        let values = try entries(dictionary)
        let pairs = try values.keys.sorted().map { key in [key, try projection(values[key]!, depth: depth + 1)] }
        return String(decoding: try JSONSerialization.data(withJSONObject: pairs, options: [.sortedKeys]), as: UTF8.self)
    }
    static func projection(_ object: CGPDFObjectRef, depth: Int) throws -> String {
        guard depth < 8 else { throw Failure.unsupportedProjection }
        switch CGPDFObjectGetType(object) {
        case .null: return "null"
        case .boolean:
            var value: CGPDFBoolean = 0
            guard CGPDFObjectGetValue(object, .boolean, &value) else { throw Failure.inspection }
            return "boolean:\(value)"
        case .integer:
            var value: CGPDFInteger = 0
            guard CGPDFObjectGetValue(object, .integer, &value) else { throw Failure.inspection }
            return "integer:\(value)"
        case .real:
            var value: CGPDFReal = 0
            guard CGPDFObjectGetValue(object, .real, &value), value.isFinite else { throw Failure.inspection }
            return "real:" + number(Double(value))
        case .name:
            var value: UnsafePointer<CChar>?
            guard CGPDFObjectGetValue(object, .name, &value), let value else { throw Failure.inspection }
            return "name:" + String(cString: value)
        case .string:
            var value: CGPDFStringRef?
            guard CGPDFObjectGetValue(object, .string, &value), let value else { throw Failure.inspection }
            return "string:" + hex(value)
        case .array:
            var value: CGPDFArrayRef?
            guard CGPDFObjectGetValue(object, .array, &value), let value, CGPDFArrayGetCount(value) <= 128 else { throw Failure.inspection }
            let parts = try (0..<CGPDFArrayGetCount(value)).map { i -> String in
                var child: CGPDFObjectRef?
                guard CGPDFArrayGetObject(value, i, &child), let child else { throw Failure.inspection }
                return try projection(child, depth: depth + 1)
            }
            return "array:" + String(decoding: try JSONSerialization.data(withJSONObject: parts), as: UTF8.self)
        case .dictionary:
            var value: CGPDFDictionaryRef?
            guard CGPDFObjectGetValue(object, .dictionary, &value), let value else { throw Failure.inspection }
            return "dictionary:" + (try dictionaryProjection(value, depth: depth + 1))
        case .stream:
            var value: CGPDFStreamRef?
            guard CGPDFObjectGetValue(object, .stream, &value), let value, let dictionary = CGPDFStreamGetDictionary(value) else { throw Failure.inspection }
            return "stream:" + (try dictionaryProjection(dictionary, depth: depth + 1)) + ":decodedSHA256:" + (try hash(streamData(value)))
        @unknown default: throw Failure.unsupportedProjection
        }
    }
}
#endif
