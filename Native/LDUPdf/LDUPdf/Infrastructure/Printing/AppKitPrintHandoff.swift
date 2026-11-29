import AppKit
import CoreGraphics
import Foundation

@MainActor enum AppKitPrintHandoff {
    static func review(_ view: PrintSheetView, in window: NSWindow) async throws -> Bool {
        guard window.isVisible, window.attachedSheet == nil else { throw OperationError(code: .revisionConflict) }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 440, height: 330))
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.documentView = view
        defer { scroll.documentView = nil }
        scroll.allowsMagnification = true
        scroll.minMagnification = 0.2
        scroll.magnification = min(scroll.contentSize.width / (view.layout.paper.width + 24),
                                   scroll.contentSize.height / (view.layout.paper.height + 12))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, view.bounds.height - scroll.contentView.bounds.height)))
        scroll.reflectScrolledClipView(scroll.contentView)

        let settings = view.request.settings
        let alert = NSAlert()
        alert.messageText = "Print Preview"
        alert.informativeText = "\(view.pages.count) selected pages · \(settings.copies) copies · "
            + "\(view.layout.paperLabel) · \(settings.orientation.rawValue.capitalized) · "
            + "\(settings.pagesPerSheet.rawValue) pages per sheet\n\n"
            + "Pages print as images. Clicking Print in the macOS dialog sends these pages to the selected printer, which may be on a network."
        alert.accessoryView = scroll
        alert.addButton(withTitle: "Choose Printer…")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        let choice: NSApplication.ModalResponse = await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: window) { continuation.resume(returning: $0) }
        }
        return choice == .alertFirstButtonReturn
    }

    // The standalone panel chooses and approves a destination. It does not own
    // the print operation, so the coordinator can revalidate after it returns.
    static func confirm(_ view: PrintSheetView, in window: NSWindow) async throws -> PrintCoordinator.Handoff? {
        guard window.isVisible, window.attachedSheet == nil else { throw OperationError(code: .revisionConflict) }
        let settings = view.request.settings
        let info = NSPrintInfo(dictionary: [
            .copies: settings.copies,
            .allPages: true,
            .mustCollate: true,
            .reversePageOrder: false,
            .pagesAcross: 1,
            .pagesDown: 1,
            .headerAndFooter: false
        ])
        let orientation: NSPrintInfo.PaperOrientation = settings.orientation == .portrait ? .portrait : .landscape
        info.paperSize = settings.orientation == .portrait
            ? view.layout.paper : NSSize(width: view.layout.paper.height, height: view.layout.paper.width)
        info.orientation = orientation
        info.scalingFactor = 1
        info.jobDisposition = .spool

        let panel = NSPrintPanel()
        // Range, copies, paper, orientation and N-up were reviewed in the
        // preceding sheet. Native driver substitutions are checked below.
        panel.options = []
        panel.jobStyleHint = .noPresets
        let choice: NSPrintPanel.Result = await withCheckedContinuation { continuation in
            panel.beginSheet(using: info, on: window) { continuation.resume(returning: $0) }
        }
        guard choice == .printed else { return nil }
        try validateApprovedSettings(info, view: view, orientation: orientation)

        // Margins are part of the reviewed layout. The driver must be able to
        // image the whole content rectangle without any extra imposition.
        info.leftMargin = PrintLayout.margin
        info.rightMargin = PrintLayout.margin
        info.topMargin = PrintLayout.margin
        info.bottomMargin = PrintLayout.margin
        info.isHorizontallyCentered = true
        info.isVerticallyCentered = true
        info.horizontalPagination = .clip
        info.verticalPagination = .clip

        return { [weak window] in
            guard window?.isVisible == true, NSPrintOperation.current == nil else {
                throw OperationError(code: .revisionConflict)
            }
            try validateApprovedSettings(info, view: view, orientation: orientation)
            try Task.checkCancellation()
            let operation = NSPrintOperation(view: view, printInfo: info)
            operation.jobTitle = "LDUPdf"
            operation.showsPrintPanel = false
            operation.showsProgressPanel = true
            operation.canSpawnSeparateThread = false
            let completed = operation.run()
            let disposition = operation.printInfo.jobDisposition
            return .init(accepted: completed && disposition == .spool, cancelled: disposition == .cancel)
        }
    }

    private static func validateApprovedSettings(_ info: NSPrintInfo, view: PrintSheetView,
                                                 orientation: NSPrintInfo.PaperOrientation) throws {
        guard info.jobDisposition == .spool else { throw OperationError(code: .unsupportedContent) }
        guard !info.printer.name.isEmpty else { throw OperationError(code: .destinationUnavailable) }
        let attributes = info.dictionary()
        func number(_ key: NSPrintInfo.AttributeKey) -> NSNumber? { attributes[key.rawValue] as? NSNumber }
        let paper = info.paperSize
        let reviewed = view.layout.paper
        let content = view.layout.content.offsetBy(dx: (paper.width - reviewed.width) / 2,
                                                    dy: (paper.height - reviewed.height) / 2)
        guard info.orientation == orientation,
              abs(paper.width - reviewed.width) <= 1, abs(paper.height - reviewed.height) <= 1,
              info.imageablePageBounds.contains(content), info.scalingFactor == 1,
              number(.copies)?.intValue == view.request.settings.copies,
              view.request.settings.copies == 1 || number(.mustCollate)?.boolValue == true,
              number(.allPages)?.boolValue == true, !info.isSelectionOnly,
              (number(.pagesAcross)?.intValue ?? 1) == 1, (number(.pagesDown)?.intValue ?? 1) == 1,
              number(.reversePageOrder)?.boolValue != true, number(.headerAndFooter)?.boolValue != true else {
            throw OperationError(code: .unsupportedContent)
        }
    }
}
