import CoreGraphics
import Foundation
@testable import LDUPdf

/// Test-only independent semantic graph readback. No worker/private native API
/// is linked into the host. Encoded-byte conservation remains separately proved
/// by the production raw graph gate and its existing corruption controls.
nonisolated enum T033IndependentInventory {
    static func read(_ bytes: Data) throws -> [NSArray] {
        guard let provider = CGDataProvider(data: bytes as CFData), let document = CGPDFDocument(provider) else {
            throw OperationError(code: .verificationFailed)
        }
        let pages = try (1...document.numberOfPages).map { index -> CGPDFDictionaryRef in
            guard let page = document.page(at: index), let dictionary = page.dictionary else { throw OperationError(code: .verificationFailed) }
            return dictionary
        }
        var budget = 20_000
        func members(_ dictionary: CGPDFDictionaryRef) -> [String: CGPDFObjectRef] {
            var values: [String: CGPDFObjectRef] = [:]
            withUnsafeMutablePointer(to: &values) { pointer in
                CGPDFDictionaryApplyFunction(dictionary, { key, object, context in
                    context!.assumingMemoryBound(to: [String: CGPDFObjectRef].self).pointee[String(cString: key)] = object
                }, pointer)
            }
            return values
        }
        func dictionary(_ value: CGPDFDictionaryRef, depth: Int, excluding: Set<String> = []) throws -> NSArray {
            let values = members(value)
            return ["dictionary", try values.keys.sorted().filter { !excluding.contains($0) }.map { key -> NSArray in
                [key, try object(values[key]!, depth: depth + 1)]
            }] as NSArray
        }
        func object(_ value: CGPDFObjectRef, depth: Int) throws -> NSArray {
            budget -= 1
            guard depth < 24, budget >= 0 else { throw OperationError(code: .verificationFailed) }
            switch CGPDFObjectGetType(value) {
            case .null: return ["null"]
            case .boolean:
                var result: CGPDFBoolean = 0
                guard CGPDFObjectGetValue(value, .boolean, &result) else { break }
                return ["boolean", result != 0]
            case .integer, .real:
                var result: CGPDFReal = 0
                if CGPDFObjectGetType(value) == .integer {
                    var integer: CGPDFInteger = 0
                    guard CGPDFObjectGetValue(value, .integer, &integer) else { break }
                    result = CGPDFReal(integer)
                } else if !CGPDFObjectGetValue(value, .real, &result) { break }
                guard result.isFinite else { break }
                return ["number", Double(result)]
            case .name:
                var result: UnsafePointer<CChar>?
                guard CGPDFObjectGetValue(value, .name, &result), let result else { break }
                return ["name", String(cString: result)]
            case .string:
                var result: CGPDFStringRef?
                guard CGPDFObjectGetValue(value, .string, &result), let result,
                      let data = CGPDFStringGetBytePtr(result) else { break }
                return ["string", Data(bytes: data, count: CGPDFStringGetLength(result))]
            case .array:
                var result: CGPDFArrayRef?
                guard CGPDFObjectGetValue(value, .array, &result), let result else { break }
                return ["array", try (0..<CGPDFArrayGetCount(result)).map { index -> NSArray in
                    var child: CGPDFObjectRef?
                    guard CGPDFArrayGetObject(result, index, &child), let child else { throw OperationError(code: .verificationFailed) }
                    return try object(child, depth: depth + 1)
                }] as NSArray
            case .dictionary:
                var result: CGPDFDictionaryRef?
                guard CGPDFObjectGetValue(value, .dictionary, &result), let result else { break }
                if let ordinal = pages.firstIndex(where: { $0 == result }) { return ["page-reference", ordinal + 1] }
                return try dictionary(result, depth: depth)
            case .stream:
                var result: CGPDFStreamRef?, format = CGPDFDataFormat.raw
                guard CGPDFObjectGetValue(value, .stream, &result), let result,
                      let entries = CGPDFStreamGetDictionary(result),
                      let data = CGPDFStreamCopyData(result, &format) as Data?, data.count <= 16 * 1024 * 1024 else { break }
                return ["stream", try dictionary(entries, depth: depth, excluding: ["Length", "Filter", "DecodeParms"]), data]
            @unknown default: break
            }
            throw OperationError(code: .verificationFailed)
        }
        var rows: [NSArray] = []
        if let info = document.info { rows.append(["Info", try dictionary(info, depth: 0)]) }
        if let catalog = document.catalog { rows.append(["Catalog", try dictionary(catalog, depth: 0, excluding: ["Pages"])]) }
        for (index, page) in pages.enumerated() {
            for name in ["Resources", "Annots"] {
                var value: CGPDFObjectRef?
                if CGPDFDictionaryGetObject(page, name, &value), let value {
                    rows.append([name == "Resources" ? "Resources" : "Annotations", index + 1, try object(value, depth: 0)])
                }
            }
        }
        return rows
    }
}
