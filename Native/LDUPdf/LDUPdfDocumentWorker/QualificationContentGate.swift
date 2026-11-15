#if DEBUG
import CoreGraphics
import Foundation

/// Deliberately narrow admission profile for the E1 prototype, not a production sanitizer.
/// Action-bearing documents are refused rather than asking a display/form API to execute them.
enum QualificationContentGate {
    private static func contains(_ dictionary: CGPDFDictionaryRef, _ key: String) -> Bool {
        var object: CGPDFObjectRef?
        return key.withCString { CGPDFDictionaryGetObject(dictionary, $0, &object) }
    }
    private static func reject() throws -> Never {
        throw NSError(domain: "LDUPdf.Qualification", code: 5)
    }
    static func inspect(_ data: Data) throws {
        guard let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider), let catalog = document.catalog else {
            throw NSError(domain: "LDUPdf.Qualification", code: 1)
        }
        guard !document.isEncrypted else { try reject() }
        if contains(catalog, "OpenAction") || contains(catalog, "AA") { try reject() }
        var form: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(catalog, "AcroForm", &form), let form, contains(form, "XFA") { try reject() }
        guard document.numberOfPages > 0, document.numberOfPages <= 1000 else {
            throw NSError(domain: "LDUPdf.Qualification", code: 2)
        }
        for index in 1...document.numberOfPages {
            guard let page = document.page(at: index), let dictionary = page.dictionary else {
                throw NSError(domain: "LDUPdf.Qualification", code: 1)
            }
            if contains(dictionary, "AA") { try reject() }
            var annotations: CGPDFArrayRef?
            if CGPDFDictionaryGetArray(dictionary, "Annots", &annotations), let annotations {
                guard CGPDFArrayGetCount(annotations) <= 1024 else { throw NSError(domain: "LDUPdf.Qualification", code: 2) }
                for index in 0..<CGPDFArrayGetCount(annotations) {
                    var annotation: CGPDFDictionaryRef?
                    guard CGPDFArrayGetDictionary(annotations, index, &annotation), let annotation else { try reject() }
                    if contains(annotation, "A") || contains(annotation, "AA") { try reject() }
                }
            }
        }
    }
}
#endif
