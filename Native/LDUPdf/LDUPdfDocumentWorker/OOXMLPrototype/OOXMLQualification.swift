#if DEBUG
import Foundation

/// Six finite DEBUG probes, reached only through DocumentWorkerClient's existing
/// signed descriptor transfer. This does not register a production converter.
nonisolated enum OOXMLQualification {
    static func accepts(_ checkpoint: DescriptorQualificationCheckpoint) -> Bool { checkpoint.rawValue.hasPrefix("ooxml") }
    static func run(_ bytes: Data, checkpoint: DescriptorQualificationCheckpoint, safePoint: () throws -> Void) throws -> Data {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        try safePoint()
        return try autoreleasepool {
            switch checkpoint.rawValue {
            case "ooxmlPDFToDOCX": return try OOXMLExport.word(OOXMLExport.inspect(bytes, safePoint: safePoint), safePoint: safePoint)
            case "ooxmlPDFToXLSX": return try OOXMLExport.sheet(OOXMLExport.inspect(bytes, safePoint: safePoint), safePoint: safePoint)
            case "ooxmlPDFToPPTX": return try OOXMLExport.presentation(OOXMLExport.inspect(bytes, safePoint: safePoint), safePoint: safePoint)
            case "ooxmlDOCXToPDF": return try OOXMLImport.render(OOXMLImport.word(OOXMLPackage(bytes, safePoint: safePoint), safePoint: safePoint), safePoint: safePoint)
            case "ooxmlXLSXToPDF": return try OOXMLImport.render(OOXMLImport.sheet(OOXMLPackage(bytes, safePoint: safePoint), safePoint: safePoint), safePoint: safePoint)
            case "ooxmlXLSXSheet2B2C3ToPDF":
                let selection = OOXMLSheetSelection(sheetOrdinal: 1, first: OOXMLCell(row: 2, column: 2), last: OOXMLCell(row: 3, column: 3))
                return try OOXMLImport.render(OOXMLImport.sheet(OOXMLPackage(bytes, safePoint: safePoint), selection: selection, safePoint: safePoint), safePoint: safePoint)
            case "ooxmlPPTXToPDF": return try OOXMLImport.render(OOXMLImport.presentation(OOXMLPackage(bytes, safePoint: safePoint), safePoint: safePoint), safePoint: safePoint)
            case "ooxmlPDFPages2Then1ToDOCX", "ooxmlPDFPages2Then1ToXLSX", "ooxmlPDFPages2Then1ToPPTX":
                let all = try OOXMLExport.inspect(bytes, safePoint: safePoint)
                guard all.count >= 2 else { throw OperationError(code: .unsupportedContent) }
                let selected = [all[1], all[0]]
                if checkpoint.rawValue.hasSuffix("DOCX") { return try OOXMLExport.word(selected, safePoint: safePoint) }
                if checkpoint.rawValue.hasSuffix("XLSX") { return try OOXMLExport.sheet(selected, safePoint: safePoint) }
                return try OOXMLExport.presentation(selected, safePoint: safePoint)
            default: throw OperationError(code: .providerUnqualified)
            }
        }
    }
}
#endif
