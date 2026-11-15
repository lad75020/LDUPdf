import CoreGraphics
import Foundation

/// Covers page dictionary properties absent from the legacy catalog/resource
/// inventory. Every unhandled key is compared, including page metadata, groups,
/// actions and custom payload. Cyclic/oversized graphs refuse rather than vanish.
nonisolated enum T033PageProperties {
    indirect enum Value: Equatable {
        case absent, null, boolean(Bool), integer(Int), real(Double), name(String), bytes(Data)
        case array([Value]), dictionary([String: Value]), stream([String: Value], Data, Int)
    }
    private final class Walk {
        var active = Set<UInt>(), nodes = 0, bytes = 0
        func object(_ object: CGPDFObjectRef, depth: Int) throws -> Value {
            nodes += 1
            guard nodes <= 16_384, depth <= 32 else { throw OperationError(code: .resourceLimit) }
            switch CGPDFObjectGetType(object) {
            case .null: return .null
            case .boolean:
                var x: CGPDFBoolean = 0; guard CGPDFObjectGetValue(object,.boolean,&x) else { throw OperationError(code: .unsupportedContent) }; return .boolean(x != 0)
            case .integer:
                var x: CGPDFInteger = 0; guard CGPDFObjectGetValue(object,.integer,&x) else { throw OperationError(code: .unsupportedContent) }; return .integer(x)
            case .real:
                var x: CGPDFReal = 0; guard CGPDFObjectGetValue(object,.real,&x), x.isFinite else { throw OperationError(code: .unsupportedContent) }; return .real(Double(x))
            case .name:
                var x: UnsafePointer<CChar>?; guard CGPDFObjectGetValue(object,.name,&x), let x else { throw OperationError(code: .unsupportedContent) }
                let s = String(cString: x); guard s.utf8.count <= 4096 else { throw OperationError(code: .resourceLimit) }; return .name(s)
            case .string:
                var x: CGPDFStringRef?; guard CGPDFObjectGetValue(object,.string,&x), let x else { throw OperationError(code: .unsupportedContent) }
                let n = CGPDFStringGetLength(x); try charge(n)
                guard let p = CGPDFStringGetBytePtr(x) else { if n == 0 { return .bytes(Data()) }; throw OperationError(code: .unsupportedContent) }
                return .bytes(Data(bytes: p,count: n))
            case .array:
                var x: CGPDFArrayRef?; guard CGPDFObjectGetValue(object,.array,&x), let x else { throw OperationError(code: .unsupportedContent) }
                let address = UInt(bitPattern: x.rawValue); guard active.insert(address).inserted else { throw OperationError(code: .unsupportedContent) }; defer { active.remove(address) }
                let n = CGPDFArrayGetCount(x); guard n <= 4096 else { throw OperationError(code: .resourceLimit) }
                var result: [Value] = []
                for i in 0..<n {
                    var child: CGPDFObjectRef?; guard CGPDFArrayGetObject(x,i,&child), let child else { throw OperationError(code: .unsupportedContent) }
                    result.append(try self.object(child,depth: depth+1))
                }; return .array(result)
            case .dictionary:
                var x: CGPDFDictionaryRef?; guard CGPDFObjectGetValue(object,.dictionary,&x), let x else { throw OperationError(code: .unsupportedContent) }
                return .dictionary(try dictionary(x,depth: depth+1, excluding: []))
            case .stream:
                var x: CGPDFStreamRef?; guard CGPDFObjectGetValue(object,.stream,&x), let x else { throw OperationError(code: .unsupportedContent) }
                var format = CGPDFDataFormat.raw
                guard let data = CGPDFStreamCopyData(x,&format) else { throw OperationError(code: .unsupportedContent) }
                try charge(CFDataGetLength(data))
                guard let streamDictionary = CGPDFStreamGetDictionary(x) else { throw OperationError(code: .unsupportedContent) }
                return .stream(try dictionary(streamDictionary,depth: depth+1, excluding: []),data as Data,Int(format.rawValue))
            @unknown default: throw OperationError(code: .unsupportedContent)
            }
        }
        func charge(_ n: Int) throws { guard n >= 0, n <= 8_388_608-bytes else { throw OperationError(code: .resourceLimit) }; bytes += n }
        func dictionary(_ d: CGPDFDictionaryRef, depth: Int, excluding: Set<String>) throws -> [String: Value] {
            let address = UInt(bitPattern: d.rawValue); guard active.insert(address).inserted else { throw OperationError(code: .unsupportedContent) }; defer { active.remove(address) }
            final class Keys { var names: [String] = []; var overflow = false }
            let keys = Keys()
            CGPDFDictionaryApplyFunction(d, { key, _, context in
                guard let context else { return }; let owner = Unmanaged<Keys>.fromOpaque(context).takeUnretainedValue()
                if owner.names.count >= 4096 { owner.overflow = true; return }
                let name = String(cString: key); if name.utf8.count > 4096 { owner.overflow = true; return }; owner.names.append(name)
            }, Unmanaged.passUnretained(keys).toOpaque())
            guard !keys.overflow, Set(keys.names).count == keys.names.count else { throw OperationError(code: .resourceLimit) }
            var result: [String: Value] = [:]
            for key in keys.names.sorted() where !excluding.contains(key) {
                var value: CGPDFObjectRef?
                guard CGPDFDictionaryGetObject(d,key,&value), let value else { throw OperationError(code: .unsupportedContent) }
                result[key] = try object(value,depth: depth+1)
            }; return result
        }
    }
    static func snapshot(_ page: CGPDFPage) throws -> [[String: Value]] {
        guard let dictionary = page.dictionary else { throw OperationError(code: .invalidPDF) }
        let walk = Walk()
        var result = [try walk.dictionary(dictionary,depth: 0,excluding: ["Parent","Contents","Resources","Annots","MediaBox","CropBox","Rotate"])]
        var parent: CGPDFDictionaryRef?, current = dictionary, seen = Set<UInt>()
        while CGPDFDictionaryGetDictionary(current,"Parent",&parent), let ancestor = parent {
            guard result.count <= 32, seen.insert(UInt(bitPattern: ancestor.rawValue)).inserted else { throw OperationError(code: .unsupportedContent) }
            let extra = try walk.dictionary(ancestor,depth: 0,excluding: ["Type","Kids","Count","Parent","Resources","MediaBox","CropBox","Rotate"])
            if !extra.isEmpty { result.append(extra) }
            current = ancestor; parent = nil
        }
        return result
    }
}
