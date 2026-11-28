import Foundation
import Vision

enum OCRWorker {
    private struct RecognizedLine: Encodable {
        let page: Int
        let text: String
        let quad: PDFQuad
    }

    static func run(_ request: FoundationStageRequest, bytes: Data, safePoint: @escaping () throws -> Void,
                    report: @escaping (T101OCRProgress) -> Void) throws -> (Data?, T101StageResult) {
        try safePoint()
        let hash = try PDFCreationStageInputs.requestHash(request)
        if request.phase == .ocrCapabilities {
            let supportedRevisions = VNRecognizeTextRequest.supportedRevisions
            guard !supportedRevisions.isEmpty else { throw OperationError(code: .providerUnavailable) }
            let revisions = try supportedRevisions.sorted().map { revision in
                try safePoint()
                return try T101OCRLanguages(revision: revision, runtime: VisionOCRService.runtimeLanguages(revision: revision),
                    searchable: VisionOCRService.availableLanguages(revision: revision, mode: .searchable),
                    editable: VisionOCRService.availableLanguages(revision: revision, mode: .editable))
            }
            return (nil, .init(requestSHA256: hash, kind: .capabilities, revisions: revisions))
        }
        guard let input = request.conversion, let config = input.ocr, !config.languages.isEmpty else {
            throw OperationError(code: .unsupportedContent)
        }
        report(.init(phase: .inventory))
        try VisionOCRService.requireQualifiedLanguages(config)
        var progress = T101OCRProgress(phase: .inspecting)
        func advance(_ phase: T101OCRProgress.Phase) {
            if phase == .inspecting || phase == .rasterizing || phase == .recognizing {
                progress = .init(phase: phase, processed: progress.processed, total: progress.total)
            } else {
                progress = .init(phase: phase)
            }
            report(progress)
        }
        report(progress)
        let observation = try VisionOCRService.recognize(bytes, config: config, source: config.selection.source,
            manifest: request.manifest, pageProgress: { processed, total in
                progress.processed = processed; progress.total = total
                report(progress)
            }, isCancelled: { checkpoint in
                guard (try? safePoint()) != nil else { return true }
                switch checkpoint {
                case .page: advance(.inspecting)
                case .beforeRaster: advance(.rasterizing)
                case .beforeVision: advance(.recognizing)
                default: break
                }
                return false
            })
        try safePoint()
        guard observation.status != .cancelled else { throw OperationError(code: .cancelled) }
        if observation.status != .observationsReady {
            guard input.confirmation == nil else { throw OperationError(code: .verificationFailed) }
            let lines = observation.pages.filter { $0.status != .recognized && $0.status != .nativeTextPreserved }.map { page in
                let reasons = page.reviewReasons.map(\.rawValue) + [page.failure?.rawValue ?? page.status.rawValue]
                return "Page \(page.sourceOrdinal + 1): \(reasons.joined(separator: ", "))"
            }
            return (nil, .init(requestSHA256: hash, kind: .needsReview,
                               reviewLines: lines.isEmpty ? ["OCR did not produce a reviewable result for the selection."] : lines))
        }
        if observation.pages.allSatisfy({ $0.status == .nativeTextPreserved }) {
            guard input.confirmation == nil else { throw OperationError(code: .verificationFailed) }
            return (nil, .init(requestSHA256: hash, kind: .unchanged))
        }
        let cancelled: (OCRCompositor.Checkpoint) -> Bool = { checkpoint in
            guard (try? safePoint()) != nil else { return true }
            if checkpoint == .verification { advance(.verifying) }
            return false
        }
        advance(.composing)
        let first = try OCRCompositor.compose(bytes, source: config.selection.source, manifest: request.manifest,
                                                report: observation, isCancelled: cancelled)
        let output: Data?
        if let loss = first.loss {
            let recognized = observation.pages.flatMap { page in
                page.lines.map { RecognizedLine(page: page.sourceOrdinal, text: $0.text, quad: $0.quad) }
            }
            let lines = [loss.disclosure] + loss.regions.map { region in
                let rect = region.bounds
                return "Page \(region.pageOrdinal + 1): x \(rect.x), y \(rect.y), width \(rect.width), height \(rect.height) pt"
            } + recognized.map { "Page \($0.page + 1) text: \(String(reflecting: $0.text))" }
            let token = try ConversionExportWorker.token([try ConversionExportWorker.token(request.transport.operation),
                try ConversionExportWorker.token(request.transport.sources[0].revision),
                try ConversionExportWorker.token(config), try ConversionExportWorker.token(recognized),
                try ConversionExportWorker.token(lines)])
            guard let confirmation = input.confirmation else {
                return (nil, .init(requestSHA256: hash, kind: .editableLoss, reviewLines: lines, confirmation: token))
            }
            guard confirmation == token else { throw OperationError(code: .verificationFailed) }
            advance(.composing)
            output = try OCRCompositor.compose(bytes, source: config.selection.source, manifest: request.manifest,
                report: observation, accepting: loss, isCancelled: cancelled).bytes
        } else {
            guard input.confirmation == nil else { throw OperationError(code: .verificationFailed) }
            output = first.bytes
        }
        guard let output else { throw OperationError(code: .verificationFailed) }
        let (stage, result) = try ConversionExportWorker.package([output], kind: .pdf, request: request, safePoint: safePoint)
        return (stage, result)
    }
}
