#if DEBUG
import Foundation

/// Fixed synthetic canaries ONLY, actual serialized bytes. Equal-length changes
/// preserve xref/stream lengths. No resource graph writer, serializer or repair.
/// A missing/ambiguous sentinel fails; it never becomes a successful control.
nonisolated enum T033QualificationLoss {
    static func perturb(_ candidate: Data, source: Data, mode: String,
                        capture: ((Data, Data) -> Void)? = nil) throws -> Data {
        if mode == "t033KeepOldText" { capture?(candidate,source); return source }
        let before: String, after: String
        switch mode {
        case "t033LoseFont": before = "/Courier"; after = "/CourieX"
        case "t033LoseImage": before = "FF0000>"; after = "0000FF>"
        case "t033LoseForm": before = "T033Field"; after = "T034Field"
        case "t033LoseAnnotation": before = "ANNOT_T033"; after = "ANNOT_T034"
        case "t033LoseMetadata": before = "T033 metadata canary"; after = "T033 metadata canarX"
        default: throw OperationError(code: .unsupportedContent)
        }
        let needle = Data(before.utf8), replacement = Data(after.utf8)
        guard candidate.count <= 32*1024*1024, needle.count == replacement.count,
              let range = candidate.range(of: needle), candidate.range(of: needle, in: range.upperBound..<candidate.endIndex) == nil else {
            throw OperationError(code: .verificationFailed)
        }
        var output = candidate; output.replaceSubrange(range,with: replacement)
        capture?(candidate,output)
        return output
    }
}
#endif
