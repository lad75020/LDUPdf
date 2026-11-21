import AppKit
import CoreGraphics
import CoreText
import CryptoKit
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// Observational SDK diagnostic only. A passing selector proves execution basics,
/// not a production correction, admitted stage, preservation, or font fidelity.
@MainActor final class TypedDAProfileProbeTests: XCTestCase {
    nonisolated func testDocumentedStringDefaultAppearanceAgainstPropertyOnly() {
        NativeExecutionLane.queue.sync {
            autoreleasepool {
                let source = ReviewFixture.pdf(), originalData = source
                let annotationName = UUID().uuidString
                // Each variant opens the SAME original bytes, never A's output.
                for setDA in [false, true] {
                    autoreleasepool {
                        observe(source: source, annotationName: annotationName, setDA: setDA)
                    }
                }
                XCTAssertEqual(source, originalData)
                XCTAssertEqual(source, ReviewFixture.pdf())
            }
        }
    }

    nonisolated private func observe(source: Data, annotationName: String, setDA: Bool) {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        let variant = setDA ? "B-documented-String" : "A-property-only"
        add(Self.pdfAttachment(source, name: "T042-typed-DA-\(variant)-owned-source"))
        XCTAssertFalse(source.isEmpty)
        let text = "Ada e\u{0301}", da = "/Helvetica 66 Tf 0 g"
        let bounds = CGRect(x: 40, y: 80, width: 160, height: 80)
        var report = [
            "SDK_DIAGNOSTIC_ONLY; no stage admission or production fix claim",
            "variant=\(variant)", "source.sha256=\(Self.hash(source))",
            "selected.page.zeroBased=1", "selected.NM=\(annotationName)",
            "requested.font.name=Helvetica", "requested.font.size=66",
            "requested.bounds=40,80,160,80",
            "requested.contents.utf16=0041,0064,0061,0020,0065,0301",
            "defaultAppearance.key.rawValue=\(Self.safeASCII(PDFAnnotationKey.defaultAppearance.rawValue))",
            "requested.DA=\(da)", "setter.invoked=\(setDA)"
        ]
        var phase = "open-source", completed = false
        defer {
            report.append("probe.completed=\(completed); last.phase=\(phase)")
            let attachment = XCTAttachment(string: String(report.joined(separator: "\n").prefix(8192)))
            attachment.name = "T042-typed-DA-\(variant)-observations"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        do {
            let document = try XCTUnwrap(PDFDocument(data: source))
            XCTAssertEqual(document.pageCount, 2)
            let originalCounts = (0..<document.pageCount).map { document.page(at: $0)?.annotations.count ?? -1 }
            report.append("source.pageCount=\(document.pageCount); source.annotationCounts=\(originalCounts)")
            let page = try XCTUnwrap(document.page(at: 1))
            phase = "resolve-font"
            let font = try XCTUnwrap(NSFont(name: "Helvetica", size: 66))
            report.append("resolved.font=\(Self.fontDescription(font))")
            XCTAssertEqual(font.fontName, "Helvetica")
            XCTAssertEqual(font.pointSize, 66)
            // Same public CoreText layout/fallback observations as the producer,
            // with the requested literal size kept fixed for this DA experiment.
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            let width = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
            let layoutFits = width.isFinite && width <= bounds.width - 4 && ascent + descent + leading <= bounds.height - 4
            report.append("layout.width=\(width); ascent=\(ascent); descent=\(descent); leading=\(leading); fits.inset2=\(layoutFits)")
            let runs = CTLineGetGlyphRuns(line) as NSArray
            var runsHelvetica = runs.count > 0 && runs.count <= 16
            for value in runs.prefix(16) {
                guard CFGetTypeID(value as CFTypeRef) == CTRunGetTypeID() else {
                    runsHelvetica = false; continue
                }
                let attributes = CTRunGetAttributes(value as! CTRun) as NSDictionary
                guard let runFont = attributes[kCTFontAttributeName], CFGetTypeID(runFont as CFTypeRef) == CTFontGetTypeID() else {
                    runsHelvetica = false; continue
                }
                let name = CTFontCopyPostScriptName(runFont as! CTFont) as String
                report.append("layout.run.font=\(Self.safeASCII(name))")
                runsHelvetica = runsHelvetica && name == "Helvetica"
            }
            report.append("layout.all.runs.Helvetica=\(runsHelvetica)")
            let annotation = PDFAnnotation(bounds: bounds, forType: .freeText, withProperties: nil)
            annotation.contents = text; annotation.font = font
            annotation.fontColor = .black; annotation.color = .clear
            let border = PDFBorder(); border.lineWidth = 0; annotation.border = border
            let named = annotation.setValue(annotationName, forAnnotationKey: .name)
            report.append("NM.setter.return=\(named)")
            XCTAssertTrue(named)
            report.append("font.before.DA.setter=\(Self.fontDescription(annotation.font))")
            // Documented string value only; no NSData, private selector or rewrite.
            // Record Bool NOW, before the call to dataRepresentation().
            if setDA {
                let accepted = annotation.setValue(da, forAnnotationKey: .defaultAppearance)
                report.append("DA.setter.return=\(accepted)")
            } else {
                report.append("DA.setter.return=NOT_CALLED")
            }
            report.append("font.after.DA.setter=\(Self.fontDescription(annotation.font))")
            page.addAnnotation(annotation)
            phase = "serialize"
            let raw = try XCTUnwrap(document.dataRepresentation())
            // Keep the unmodified SDK bytes before ANY post-save assertions/readers.
            add(Self.pdfAttachment(raw, name: "T042-typed-DA-\(variant)-raw-SDK"))
            report.append("raw.bytes=\(raw.count); raw.sha256=\(Self.hash(raw))")
            report.append("font.after.serialization=\(Self.fontDescription(annotation.font))")
            XCTAssertFalse(raw.isEmpty)
            XCTAssertNotEqual(raw, source)
            phase = "CoreGraphics-diagnostic"
            let stored = Self.rawDA(raw, annotationName: annotationName)
            report += stored.details
            report.append("rawDA.type=\(stored.type); rawDA.knownValue=\(stored.value)")
            XCTAssertTrue(stored.found, "Actual NM must occur once, on page 2, in the SDK bytes")
            phase = "PDFKit-getter-diagnostic"
            // Ordinary PDFKit reopen is an SDK observation, NOT strict-reader
            // admission (the raw FontFile2 may lack Length). No core import runs.
            let reopened = try XCTUnwrap(PDFDocument(data: raw))
            report.append("reopened.pageCount=\(reopened.pageCount)")
            XCTAssertEqual(reopened.pageCount, 2)
            let selectedPage = try XCTUnwrap(reopened.page(at: 1))
            let matches = selectedPage.annotations.filter { ($0.value(forAnnotationKey: .name) as? String) == annotationName }
            report.append("reopened.selected.NM.matches=\(matches.count)")
            XCTAssertEqual(matches.count, 1)
            let selected = try XCTUnwrap(matches.first)
            let allMatches = (0..<reopened.pageCount).reduce(0) { count, index in
                count + (reopened.page(at: index)?.annotations.filter { ($0.value(forAnnotationKey: .name) as? String) == annotationName }.count ?? 0)
            }
            report.append("reopened.NM.total.matches=\(allMatches); annotationCounts=\((0..<reopened.pageCount).map { reopened.page(at: $0)?.annotations.count ?? -1 })")
            XCTAssertEqual(allMatches, 1)
            XCTAssertEqual(reopened.page(at: 0)?.annotations.count, originalCounts[0])
            XCTAssertEqual(selectedPage.annotations.count, originalCounts[1] + 1)
            XCTAssertEqual(selected.value(forAnnotationKey: .name) as? String, annotationName)
            let exactText = selected.contents.map { Array($0.utf16) == Array(text.utf16) } ?? false
            let exactBounds = selected.bounds == bounds
            let reopenedFont = selected.font
            report.append("font.after.reopen=\(Self.fontDescription(reopenedFont))")
            report.append("reopened.contents.exact.utf16=\(exactText); reopened.bounds.exact=\(exactBounds)")
            // Mismatches are observations and never block the other variant.
            // 66 stays the requested size; a baseline getter of 12 is no waiver.
            let fontMatches = reopenedFont.map { $0.fontName == "Helvetica" && $0.pointSize == 66 } ?? false
            let semanticCandidate = stored.found && stored.type == "string" && stored.value == da && fontMatches && exactText && exactBounds && runsHelvetica
            report.append("semantic.DA-font-text-bounds=\(semanticCandidate ? "PASS_CANDIDATE" : "FAIL_CANDIDATE")")
            report.append("semantic.candidate.excludes=AP-glyphs,pixels,preservation,strict-admission,production-fitting,signed-worker")
            phase = "complete"; completed = true
        } catch {
            // Only fixed phase labels; no arbitrary SDK exception/document logs.
            report.append("semantic.DA-font-text-bounds=UNOBSERVED_EXECUTION_FAILURE")
            XCTFail("Typed DA diagnostic could not complete variant \(variant) at \(phase)")
        }
    }

    /// Small public dictionary read; no raw-PDF parser, repair or private helper.
    nonisolated private static func rawDA(_ bytes: Data, annotationName: String) -> (type: String, value: String, found: Bool, details: [String]) {
        guard let provider = CGDataProvider(data: bytes as CFData), let document = CGPDFDocument(provider) else {
            return ("unreadable", "<unobserved>", false, ["CG.open=false"])
        }
        defer { withExtendedLifetime(document) {} }
        guard document.numberOfPages == 2 else {
            return ("unlocated", "<unobserved>", false, ["CG.pageCount=\(document.numberOfPages)"])
        }
        var hits = 0, selected: CGPDFDictionaryRef?
        for pageNumber in 1...document.numberOfPages {
            guard let page = document.page(at: pageNumber), let dictionary = page.dictionary else { continue }
            var annotations: CGPDFArrayRef?
            guard CGPDFDictionaryGetArray(dictionary, "Annots", &annotations), let annotations,
                  CGPDFArrayGetCount(annotations) <= 64 else { continue }
            for index in 0..<CGPDFArrayGetCount(annotations) {
                var annotation: CGPDFDictionaryRef?, name: CGPDFStringRef?
                guard CGPDFArrayGetDictionary(annotations, index, &annotation), let annotation,
                      CGPDFDictionaryGetString(annotation, "NM", &name), let name,
                      pdfString(name) == annotationName else { continue }
                hits += 1
                if pageNumber == 2 { selected = annotation }
            }
        }
        var details = ["CG.pageCount=\(document.numberOfPages); CG.selected.NM.total.matches=\(hits)"]
        guard hits == 1, let selected else { return ("unlocated", "<unobserved>", false, details) }
        // Inspect only the known actual AP font resource and optional Matrix.
        // No stream scanner or Tm lexical parser is introduced for this probe.
        var ap: CGPDFDictionaryRef?, normal: CGPDFStreamRef?
        if CGPDFDictionaryGetDictionary(selected, "AP", &ap), let ap,
           CGPDFDictionaryGetStream(ap, "N", &normal), let normal,
           let dictionary = CGPDFStreamGetDictionary(normal) {
            var resources: CGPDFDictionaryRef?, fonts: CGPDFDictionaryRef?, font: CGPDFDictionaryRef?
            var baseFont: UnsafePointer<CChar>?
            if CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources), let resources,
               CGPDFDictionaryGetDictionary(resources, "Font", &fonts), let fonts,
               CGPDFDictionaryGetDictionary(fonts, "TT1", &font), let font,
               CGPDFDictionaryGetName(font, "BaseFont", &baseFont), let baseFont {
                details.append("AP.TT1.BaseFont=\(pdfName(baseFont))")
            } else { details.append("AP.TT1.BaseFont=<unobserved>") }
            var matrix: CGPDFArrayRef?
            if CGPDFDictionaryGetArray(dictionary, "Matrix", &matrix), let matrix, CGPDFArrayGetCount(matrix) == 6 {
                var values = [String]()
                for index in 0..<6 {
                    var number: CGPDFReal = 0
                    values.append(CGPDFArrayGetNumber(matrix, index, &number) && number.isFinite ? String(describing: number) : "<invalid>")
                }
                details.append("AP.Matrix=\(values.joined(separator: ","))")
            } else { details.append("AP.Matrix=<absent-or-other>") }
        } else { details.append("AP.N=<absent-or-other>") }
        var object: CGPDFObjectRef?
        guard CGPDFDictionaryGetObject(selected, "DA", &object), let object else { return ("absent", "<absent>", true, details) }
        switch CGPDFObjectGetType(object) {
        case .name:
            var name: UnsafePointer<CChar>?
            let value = CGPDFObjectGetValue(object, .name, &name) ? name.map(pdfName) ?? "<unreadable>" : "<unreadable>"
            return ("name", value, true, details)
        case .string:
            var string: CGPDFStringRef?
            let value = CGPDFObjectGetValue(object, .string, &string) ? string.map(pdfString) ?? "<unreadable>" : "<unreadable>"
            return ("string", value, true, details)
        default: return ("other", "<other>", true, details)
        }
    }

    nonisolated private static func pdfString(_ string: CGPDFStringRef) -> String {
        let count = CGPDFStringGetLength(string)
        guard count <= 128, let pointer = CGPDFStringGetBytePtr(string) else { return "<non-ASCII-or-over-limit>" }
        let bytes = UnsafeBufferPointer(start: pointer, count: count)
        guard bytes.allSatisfy({ (32...126).contains($0) }) else { return "<non-ASCII-or-over-limit>" }
        return String(decoding: bytes, as: UTF8.self)
    }

    nonisolated private static func pdfName(_ pointer: UnsafePointer<CChar>) -> String {
        var bytes = [UInt8]()
        for index in 0...128 {
            let byte = UInt8(bitPattern: pointer[index])
            if byte == 0 { return String(decoding: bytes, as: UTF8.self) }
            guard index < 128, (32...126).contains(byte) else { return "<non-ASCII-or-over-limit>" }
            bytes.append(byte)
        }
        return "<over-limit>"
    }

    nonisolated private static func safeASCII(_ text: String) -> String {
        guard text.utf8.count <= 128, text.utf8.allSatisfy({ (32...126).contains($0) }) else { return "<non-ASCII-or-over-limit>" }
        return text
    }

    nonisolated private static func fontDescription(_ font: NSFont?) -> String {
        guard let font else { return "<nil>" }
        return "name=\(safeASCII(font.fontName)); size=\(font.pointSize)"
    }

    nonisolated private static func pdfAttachment(_ bytes: Data, name: String) -> XCTAttachment {
        let attachment = XCTAttachment(data: bytes, uniformTypeIdentifier: "com.adobe.pdf")
        attachment.name = name + "-sha256-" + hash(bytes); attachment.lifetime = .keepAlways
        return attachment
    }

    nonisolated private static func hash(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}
