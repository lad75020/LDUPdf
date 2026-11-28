import Foundation

enum ConversionExportWorker {
    static func run(_ request: FoundationStageRequest, bytes: Data, safePoint: () throws -> Void) throws -> (Data?, T101StageResult) {
        guard let input = request.conversion, let command = input.export else { throw OperationError(code: .unsupportedContent) }
        let ordinals = try command.selection.range.pageIDs.map { page in
            guard let ordinal = request.manifest.pageIDs.firstIndex(of: page) else { throw OperationError(code: .revisionConflict) }
            return ordinal
        }
        do {
            let outputs: [Data]
            let reports: [DocumentLayout.Report]
            switch command.options {
            case .docx:
                let value = try WordAdapter.pdfToDOCX(bytes, pageOrdinals: ordinals, policy: .boundedReconstruction, checkCancellation: safePoint)
                (outputs, reports) = ([value.data], value.reports)
            case .xlsx:
                let value = try ExcelAdapter.pdfToXLSX(bytes, pageOrdinals: ordinals, scalarPolicy: .inferCanonical, checkCancellation: safePoint)
                (outputs, reports) = ([value.data], value.reports)
            case .pptx:
                let value = try PresentationAdapter.pdfToPPTX(bytes, pageOrdinals: ordinals, checkCancellation: safePoint)
                (outputs, reports) = ([value.data], value.reports)
            case .csv:
                let initial = try TextAdapter.pdfToCSV(bytes, pageOrdinals: ordinals, checkCancellation: safePoint)
                let tables: [TextAdapter.TableArtifact]
                switch initial {
                case .tables(let proved):
                    guard input.confirmation == nil else { throw OperationError(code: .verificationFailed) }
                    tables = proved
                case .reviewRequired(let review):
                    let exact = review.tables.map { table in
                        [[String(table.sourceOrdinal), String(table.occurrence)]] + table.rows.map { row in
                            row.flatMap { cell in
                                [cell.text] + [cell.bounds.minX, cell.bounds.minY, cell.bounds.width, cell.bounds.height]
                                    .map { String(Double($0).bitPattern, radix: 16) }
                            }
                        }
                    }
                    let token = try Self.token([PDFCreationStageInputs.digest(bytes), try Self.token(exact)])
                    guard let confirmation = input.confirmation else {
                        let lines = review.tables.flatMap { table in
                            ["Page \(table.sourceOrdinal + 1), table \(table.occurrence + 1)"]
                                + table.rows.map { $0.map(\.text).joined(separator: " | ") }
                        }
                        return (nil, .init(requestSHA256: try PDFCreationStageInputs.requestHash(request),
                            kind: .table, reviewLines: lines, confirmation: token))
                    }
                    guard confirmation == token, case .tables(let confirmed) = try TextAdapter.pdfToCSV(
                        bytes, pageOrdinals: ordinals, confirmed: review, checkCancellation: safePoint) else {
                        throw OperationError(code: .verificationFailed)
                    }
                    tables = confirmed
                }
                (outputs, reports) = (tables.map(\.data), tables.flatMap(\.reports))
            case .txt:
                let value = try TextAdapter.pdfToTXT(bytes, pageOrdinals: ordinals, checkCancellation: safePoint)
                (outputs, reports) = ([value.data], value.reports)
            case .rtf:
                let value = try TextAdapter.pdfToRTF(bytes, pageOrdinals: ordinals, checkCancellation: safePoint)
                (outputs, reports) = ([value.data], value.reports)
            case .xml:
                guard let url = Bundle.main.url(forResource: "ExportSchema", withExtension: "xsd") else {
                    throw OperationError(code: .verificationFailed)
                }
                let value = try TextAdapter.pdfToXML(bytes, pageOrdinals: ordinals, schema: Data(contentsOf: url), checkCancellation: safePoint)
                (outputs, reports) = ([value.data], value.reports)
            case .png, .jpeg, .tiff, .gif:
                let value = try RasterAdapter.fromPDF(bytes, pageOrdinals: ordinals, options: command.options, checkCancellation: safePoint)
                (outputs, reports) = (value.artifacts.map(\.data), value.reports)
            case .html:
                let value = try StaticHTMLAdapter.fromPDF(bytes, pageOrdinals: ordinals, checkCancellation: safePoint)
                let images = try ordinals.indices.map { index in
                    guard let data = value.localImages["page-\(index + 1).png"] else { throw OperationError(code: .verificationFailed) }
                    return data
                }
                guard images.count == value.localImages.count else { throw OperationError(code: .verificationFailed) }
                (outputs, reports) = ([value.html] + images, value.reports)
            }
            let fidelity = reports.reduce(into: [PDFCreationFidelity]()) { values, report in
                let state: PDFCreationFidelity.State = switch report.state {
                case .observed: .observed
                case .requiresReview: .requiresReview
                case .substituted: .substituted
                case .unsupported: .unsupported
                case .unassessed: .unassessed
                }
                let value = PDFCreationFidelity(property: report.property.rawValue, state: state, reason: report.reason)
                if !values.contains(value) { values.append(value) }
            }
            return try package(outputs, kind: .artifacts, fidelity: fidelity, request: request, safePoint: safePoint)
        } catch let error as OperationError {
            throw error
        } catch DocumentLayout.Failure.permissionDenied { throw OperationError(code: .permissionDenied) }
        catch DocumentLayout.Failure.invalidPDF { throw OperationError(code: .invalidPDF) }
        catch DocumentLayout.Failure.cancelled { throw OperationError(code: .cancelled) }
        // Same refusal mapping as T063 creation: adapter profile refusals are
        // unsupported content, never a verification failure.
        catch DocumentLayout.Failure.resourceLimit, WordAdapter.Failure.resourceLimit, ExcelAdapter.Failure.resourceLimit,
              PresentationAdapter.Failure.resourceLimit, TextAdapter.Failure.resourceLimit, RasterAdapter.Failure.resourceLimit,
              StaticHTMLAdapter.Failure.resourceLimit {
            throw OperationError(code: .resourceLimit)
        } catch ExcelAdapter.Failure.missingFormulaCache {
            throw OperationError(code: .fidelityRequiresReview)
        } catch {
            throw OperationError(code: .unsupportedContent)
        }
    }

    static func package(_ outputs: [Data], kind: T101StageResult.Kind, fidelity: [PDFCreationFidelity]? = nil,
                        request: FoundationStageRequest, safePoint: () throws -> Void) throws -> (Data, T101StageResult) {
        guard (1...101).contains(outputs.count) else { throw OperationError(code: .resourceLimit) }
        var stage = Data()
        var manifest: [T101Artifact] = []
        for output in outputs {
            try safePoint()
            guard !output.isEmpty, Int64(output.count) <= request.transport.stage.byteLimit - Int64(stage.count) else {
                throw OperationError(code: .resourceLimit)
            }
            manifest.append(.init(byteCount: output.count, sha256: PDFCreationStageInputs.digest(output)))
            stage.append(output)
        }
        return (stage, .init(requestSHA256: try PDFCreationStageInputs.requestHash(request), kind: kind,
                             artifacts: manifest, fidelity: fidelity))
    }

    static func token(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return PDFCreationStageInputs.digest(try encoder.encode(value))
    }
}
