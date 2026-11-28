import Foundation
import Testing
@testable import LDUPdf

@MainActor struct T073FormsViewModelTests {
    @Test func cancelledBatchKeepsUnattemptedDraftAtCommittedRevision() throws {
        let initial = RevisionID(rawValue: UUID()), committed = RevisionID(rawValue: UUID())
        let model = FormsViewModel()
        let first = try textField("first"), second = try textField("second")
        model.set(.text("Applied"), for: first, revision: initial)
        model.set(.text("Pending"), for: second, revision: initial)
        model.beginApply()
        try model.checkApplyCancellation()
        let operation = UUID()
        model.activeApplyOperation = operation
        let ticket = model.cancellationTicket(currentOperation: operation)
        #expect(ticket == operation)
        model.didCommit(field: first.fullyQualifiedName, revision: committed)
        model.activeApplyOperation = nil
        #expect(throws: OperationError.self) { try model.checkApplyCancellation() }
        let repeatedTicket = model.cancellationTicket(currentOperation: operation)
        #expect(repeatedTicket == nil)
        model.finishApply()
        #expect(model.draft(for: first, revision: committed) == nil)
        let refreshedSecond = try textField("second")
        #expect(model.draft(for: refreshedSecond, revision: committed) == .text("Pending"))
        #expect(model.draft(for: second, revision: initial) == nil)
        #expect(model.hasDrafts)
        model.discardDrafts()
        #expect(!model.hasDrafts)
    }

    @Test func cancellationAtWriteToRefreshHandoffSkipsRefreshAndKeepsPendingDraft() async throws {
        let initial = RevisionID(rawValue: UUID()), committed = RevisionID(rawValue: UUID())
        let model = FormsViewModel()
        let first = try textField("first"), second = try textField("second")
        model.set(.text("Applied"), for: first, revision: initial)
        model.set(.text("Pending"), for: second, revision: initial)
        model.beginApply()
        defer { model.finishApply() }
        model.didCommit(field: first.fullyQualifiedName, revision: committed)
        #expect(model.activeApplyOperation == nil)
        let ticket = model.cancellationTicket(currentOperation: nil)
        #expect(ticket == nil)
        #expect(model.applyCancellationRequested)
        #expect(throws: OperationError.self) { try model.checkApplyCancellation() }

        var inventoryStarted = false
        let notice = await model.refreshAfterApply { inventoryStarted = true }
        #expect(!inventoryStarted)
        #expect(FormsViewModel.appliedValuesMessage(refreshNotice: notice) ==
                "Form values applied. Field refresh cancelled. Reload Existing Fields to update the panel.")
        #expect(model.draft(for: first, revision: committed) == nil)
        #expect(model.draft(for: second, revision: committed) == .text("Pending"))
    }

    @Test func cancellationDoesNotForwardAnUnrelatedTicketDuringApply() {
        let model = FormsViewModel()
        let unrelated = UUID()
        model.beginApply()
        model.activeApplyOperation = UUID()
        let ticket = model.cancellationTicket(currentOperation: unrelated)
        #expect(ticket == nil)
        #expect(throws: OperationError.self) { try model.checkApplyCancellation() }
        model.finishApply()
        let ordinaryTicket = model.cancellationTicket(currentOperation: unrelated)
        #expect(ordinaryTicket == unrelated)
    }

    @Test func cancelledApplyRefreshOnlyCancelsItsOwnTaskAndReportsCommittedValues() async throws {
        let initial = RevisionID(rawValue: UUID()), committed = RevisionID(rawValue: UUID())
        let model = FormsViewModel()
        let first = try textField("first"), second = try textField("second")
        model.set(.text("Applied"), for: first, revision: initial)
        model.set(.text("Pending"), for: second, revision: initial)
        model.beginApply()
        defer { model.finishApply() }
        model.didCommit(field: first.fullyQualifiedName, revision: committed)
        let entered = AsyncStream<Void>.makeStream()
        let inventoryHold = AsyncStream<Void>.makeStream()
        defer {
            entered.continuation.finish()
            inventoryHold.continuation.finish()
        }
        let applying = Task { @MainActor in
            await model.refreshAfterApply {
                var hold = inventoryHold.stream.makeAsyncIterator()
                entered.continuation.yield(())
                _ = await hold.next()
                try Task.checkCancellation()
            }
        }
        var started = entered.stream.makeAsyncIterator()
        _ = await started.next()
        #expect(model.canCancelApply)
        #expect(!model.applyCancellationRequested)
        let unrelated = UUID()
        let ticket = model.cancellationTicket(currentOperation: unrelated)
        #expect(ticket == nil)
        #expect(model.applyCancellationRequested)
        let repeatedTicket = model.cancellationTicket(currentOperation: unrelated)
        #expect(repeatedTicket == nil)
        inventoryHold.continuation.finish()
        let notice = await applying.value
        #expect(FormsViewModel.appliedValuesMessage(refreshNotice: notice) ==
                "Form values applied. Field refresh cancelled. Reload Existing Fields to update the panel.")
        #expect(!model.canCancelApply)
        #expect(model.draft(for: first, revision: committed) == nil)
        #expect(model.draft(for: second, revision: committed) == .text("Pending"))
    }

    @Test func recoveryRequiredDuringApplyRefreshReportsCommittedValuesAndRecovery() async {
        let model = FormsViewModel()
        model.beginApply()
        defer { model.finishApply() }
        let notice = await model.refreshAfterApply { throw OperationError(code: .recoveryRequired) }
        #expect(FormsViewModel.appliedValuesMessage(refreshNotice: notice) ==
                "Form values applied. Field refresh could not finish. The PDF worker needs recovery. Choose Recover Worker before trying again.")
    }

    @Test func placementUsesSelectedCornerOfRotatedVisibleBox() {
        let media = PDFRect(x: 0, y: 0, width: 320, height: 360)
        let crop = PDFRect(x: -20, y: 20, width: 320, height: 310)
        let destination = FormsSignatureDestination(revision: .init(rawValue: UUID()), page: .init(rawValue: UUID()),
            pageLabel: "Page 1", geometry: .init(mediaBox: media, cropBox: crop, rotationDegrees: 90))
        #expect(destination.bounds(horizontal: 100, vertical: 100) == .init(x: 254, y: 150, width: 46, height: 180))
        #expect(destination.bounds(horizontal: 0, vertical: 100) == .init(x: 254, y: 20, width: 46, height: 180))
        let clockwise = FormsSignatureDestination(revision: destination.revision, page: destination.page,
            pageLabel: destination.pageLabel, geometry: .init(mediaBox: media, cropBox: crop, rotationDegrees: 270))
        #expect(clockwise.bounds(horizontal: 0, vertical: 0) == .init(x: 254, y: 150, width: 46, height: 180))
        #expect(destination.bounds(horizontal: .nan, vertical: 100) == nil)
        #expect(destination.bounds(horizontal: 101, vertical: 100) == nil)
    }

    @Test func flattenCatalogDecodesLegacyInventoryAndRejectsInvalidChoices() throws {
        let decoder = JSONDecoder()
        #expect(try decoder.decode(FormInventory.self, from: Data(#"{"fields":[]}"#.utf8)).flattenAnnotations == nil)
        let page = PageID(rawValue: UUID()), otherPage = PageID(rawValue: UUID()), identity = UUID()
        let bounds = PDFRect(x: 1, y: 2, width: 3, height: 4)
        let choice = try FormsAnnotationChoice(target: .init(pageID: page, annotationID: identity), ordinal: 2, bounds: bounds)
        let catalog = try FormFlattenAnnotationCatalog(choices: [choice], isComplete: false)
        let inventory = try FormInventory(fields: [], flattenAnnotations: catalog)
        #expect(try decoder.decode(FormInventory.self, from: JSONEncoder().encode(inventory)) == inventory)

        let duplicateID = try FormsAnnotationChoice(target: .init(pageID: otherPage, annotationID: identity), ordinal: 0, bounds: bounds)
        let duplicateOrdinal = try FormsAnnotationChoice(target: .init(pageID: page, annotationID: UUID()), ordinal: 2, bounds: bounds)
        #expect(throws: OperationError.self) { try FormFlattenAnnotationCatalog(choices: [choice, duplicateID], isComplete: true) }
        #expect(throws: OperationError.self) { try FormFlattenAnnotationCatalog(choices: [choice, duplicateOrdinal], isComplete: true) }
        #expect(throws: OperationError.self) {
            try FormsAnnotationChoice(target: choice.target, ordinal: 2, bounds: .init(x: 1, y: 2, width: 0, height: 4))
        }
        let widget = try FlattenTarget(pageID: page, field: "person.name", widgetID: UUID())
        #expect(throws: OperationError.self) { try FormsAnnotationChoice(target: widget, ordinal: 2, bounds: bounds) }
        #expect(throws: OperationError.self) {
            try FormsAnnotationChoice(target: choice.target, ordinal: FormFlattenAnnotationCatalog.maximumAnnotations, bounds: bounds)
        }
    }

    private func textField(_ name: String) throws -> FormField {
        let widget = try FormWidget(widgetID: UUID(), pageID: .init(rawValue: UUID()), bounds: .init(x: 0, y: 0, width: 10, height: 10))
        return try FormField(fieldID: UUID(), fullyQualifiedName: name, type: .text, widgets: [widget], currentValue: .text("Before"))
    }

    @Test func flattenConsentRequiresSameRevisionAndOrderedSelection() throws {
        let revision = RevisionID(rawValue: UUID())
        let page = PageID(rawValue: UUID())
        let first = FlattenTarget(pageID: page, annotationID: UUID())
        let second = FlattenTarget(pageID: page, annotationID: UUID())
        let decision = FormsFlattenDecision(revision: revision, selection: [first, second])
        let command = try decision.command(revision: revision, selection: [first, second])
        #expect(command.consent.revisionID == revision)
        #expect(command.consent.selection == [first, second])
        #expect(command.appearance == .exactStored)
        #expect(throws: OperationError.self) { try decision.command(revision: revision, selection: [second, first]) }
        #expect(throws: OperationError.self) { try decision.command(revision: revision, selection: [first]) }
        #expect(throws: OperationError.self) {
            try decision.command(revision: RevisionID(rawValue: UUID()), selection: [first, second])
        }
    }

    @Test func requiredValuesDoNotAcceptEmptyDrafts() {
        #expect(FormsViewModel.isEmpty(.text("  ")))
        #expect(FormsViewModel.isEmpty(.checkbox(false)))
        #expect(FormsViewModel.isEmpty(.checkboxState("Off")))
        #expect(FormsViewModel.isEmpty(.list([])))
        #expect(!FormsViewModel.isEmpty(.list(["selected"])))
    }
}
