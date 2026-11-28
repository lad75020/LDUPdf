import Foundation
import Observation

/// Window-owned intent and call-local outcomes. It owns no file/worker lifetime.
@MainActor @Observable final class PagesViewModel {
    var visible = false
    var comparing = false
    var operation: PagesOperation = .reorder { didSet { invalidate() } }
    var range = "1" { didSet { invalidate() } }
    var order = "" { didSet { invalidate() } }
    var insertion = "1" { didSet { invalidate() } }
    var replacementPages = "1" { didSet { invalidate() } }
    var splitGroups = "" { didSet { invalidate() } }
    var degrees = "90" { didSet { invalidate() } }
    var x = "0" { didSet { invalidate() } }
    var y = "0" { didSet { invalidate() } }
    var width = "612" { didSet { invalidate() } }
    var height = "792" { didSet { invalidate() } }
    var fileOrder = "" { didSet { invalidate() } }
    var sourceRanges: [SessionID: String] = [:] { didSet { invalidate() } }
    var otherID: SessionID? { didSet { invalidate() } }
    private(set) var inputIDs: [SessionID] = []
    private(set) var plan: PagesPlan?
    private(set) var error: String?
    private(set) var status = ""
    private(set) var outcomes: [String] = []
    private(set) var busy = false
    private(set) var cancellationRequested = false
    private(set) var sourceOutput: FileAccessSelection?
    private(set) var destinationOutput: FileAccessSelection?
    var thumbnailStart = 0
    private var references: [PageID: String] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?

    func invalidate() {
        plan = nil; error = nil; sourceOutput = nil; destinationOutput = nil
        if !busy { status = "" }
    }
    func revisionsChanged() {
        // Retire authority without erasing a terminal commit/publication failure.
        plan = nil; sourceOutput = nil; destinationOutput = nil
    }
    func show(reader: ReaderDocumentState) {
        visible = true; comparing = false; invalidate()
        otherID = nil; thumbnailStart = 0
        register(reader.model.snapshot)
        if order.isEmpty { order = reader.model.snapshot.pageIDs.indices.map { String($0 + 1) }.joined(separator: ",") }
        if splitGroups.isEmpty { splitGroups = "1" }
        range = reader.pageString.isEmpty ? "1" : reader.pageString
        inputIDs = [reader.model.snapshot.sessionID]
        fileOrder = reader.title
        status = "Choose pages and preview the literal output order."
    }
    func register(_ source: DocumentSession) {
        let stem = (source.titleForUI as NSString).deletingPathExtension.uppercased()
        for (index, page) in source.pageIDs.enumerated() where references[page] == nil && references.count < 100_000 {
            references[page] = stem + String(index + 1)
        }
    }
    func add(_ reader: ReaderDocumentState) {
        register(reader.model.snapshot)
        if !inputIDs.contains(reader.model.snapshot.sessionID) { inputIDs.append(reader.model.snapshot.sessionID) }
        otherID = reader.model.snapshot.sessionID
        sourceRanges[reader.model.snapshot.sessionID] = reader.model.snapshot.pageIDs.indices.map { String($0 + 1) }.joined(separator: ",")
    }
    func reference(_ page: PageID, ordinal: Int) -> String { references[page] ?? "Page \(ordinal + 1)" }
    func selectThumbnail(_ ordinal: Int, count: Int) {
        var values = (try? PagesRangeInput.ordinals(range, count: count)) ?? []
        if values.contains(ordinal) { values.removeAll { $0 == ordinal } }
        else { values.append(ordinal) }
        range = values.map { String($0 + 1) }.joined(separator: ",")
    }
    func preview(window: ReaderWindowState) {
        invalidate()
        guard !busy, !window.application.requiresRecovery, let reader = window.active, reader.canRead else { return }
        do { plan = try makePlan(primary: reader.model.snapshot, documents: window.pagesDocuments) }
        catch { self.error = message(error) }
    }
    private func makePlan(primary: DocumentSession, documents: [ReaderDocumentState]) throws -> PagesPlan {
        register(primary)
        var sources = [primary]
        func binding(_ source: DocumentSession) throws -> OperationSourceBinding {
            guard let revision = source.currentRevisionID else { throw OperationError(code: .revisionConflict) }
            return .init(sessionID: source.sessionID, revisionID: revision)
        }
        func selection(_ text: String, _ source: DocumentSession) throws -> PageSelection {
            .init(source: try binding(source), range: .init(pageIDs: try PagesRangeInput.ordinals(text, count: source.pageIDs.count).map { source.pageIDs[$0] }))
        }
        func other() throws -> DocumentSession {
            guard let document = documents.first(where: { $0.model.snapshot.sessionID == otherID }), document.canRead else {
                throw PagesInputError("Choose and open a PDF for this operation.")
            }
            let source = document.model.snapshot
            register(source)
            if source.sessionID != primary.sessionID { sources.append(source) }
            return source
        }
        func at(_ count: Int) throws -> Int {
            guard let number = Int(insertion), (1...(count + 1)).contains(number) else {
                throw PagesInputError("Insert Before Page must be from 1 to \(count + 1); the last value appends.")
            }
            return number - 1
        }
        func rect(resize: Bool) throws -> PDFRect {
            guard let w = Double(width), let h = Double(height), let xx = Double(x), let yy = Double(y) else {
                throw PagesInputError("Enter finite page dimensions in PDF points.")
            }
            let value = PDFRect(x: resize ? 0 : xx, y: resize ? 0 : yy, width: w, height: h)
            try PageValueAdmission.rect(value)
            return value
        }
        let command: PageCommand, orders: [[PageID]]
        let all = primary.pageIDs
        switch operation {
        case .reorder:
            let ids = try PagesRangeInput.permutation(order, count: all.count).map { all[$0] }
            command = .reorder(selection: .init(source: try binding(primary), range: .init(pageIDs: ids))); orders = [ids]
        case .insert:
            let source = otherID == nil || otherID == primary.sessionID ? primary : try other()
            let picked = try selection(range, source), position = try at(all.count)
            command = .insert(sources: [picked], at: position)
            orders = [Array(all.prefix(position)) + picked.range.pageIDs + Array(all.dropFirst(position))]
        case .replace:
            let selected = try selection(range, primary), source = try other(), copies = try selection(replacementPages, source)
            let targets = try PagesRangeInput.ordinals(range, count: all.count)
            guard zip(targets, targets.dropFirst()).allSatisfy({ $0.0 < $0.1 }), copies.range.pageIDs.count == targets.count else {
                throw PagesInputError("List distinct replacement targets in ascending order, with one replacement page per target. No change was made.")
            }
            command = .replace(selection: selected, sources: [copies])
            var replaced = all
            for (position, copy) in zip(targets, copies.range.pageIDs) { replaced[position] = copy }
            orders = [replaced]
        case .rotate, .crop, .resize, .delete, .extract:
            let selected = try selection(range, primary)
            switch operation {
            case .rotate:
                guard let angle = Int(degrees), [90, 180, 270].contains(angle) else { throw PagesInputError("Choose 90, 180 or 270 degrees clockwise.") }
                command = .rotate(selection: selected, degrees: angle); orders = [all]
            case .crop: command = .crop(selection: selected, cropBox: try rect(resize: false)); orders = [all]
            case .resize: command = .resize(selection: selected, mediaBox: try rect(resize: true)); orders = [all]
            case .delete:
                let removed = Set(selected.range.pageIDs)
                guard removed.count == selected.range.pageIDs.count, removed.count < all.count else {
                    throw PagesInputError("Delete needs distinct pages and must leave at least one page.")
                }
                command = .delete(selection: selected); orders = [all.filter { !removed.contains($0) }]
            default: command = .extract(selection: selected); orders = [selected.range.pageIDs]
            }
        case .split:
            guard splitGroups.utf8.count <= 16_384 else { throw PagesRangeInput.invalid }
            let parts = splitGroups.split(separator: ";", omittingEmptySubsequences: false)
            guard (1...1_000).contains(parts.count) else { throw PagesRangeInput.invalid }
            let groups = try parts.map { try selection(String($0), primary) }
            command = .split(groups: groups); orders = groups.map { $0.range.pageIDs }
        case .merge:
            let inputs = documents.filter { inputIDs.contains($0.model.snapshot.sessionID) }
            let names = fileOrder.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard !names.isEmpty, names.count == inputs.count, Set(names).count == names.count,
                  inputs.allSatisfy({ $0.canRead }), Set(inputs.map(\.title)).count == inputs.count else {
                throw PagesInputError("List each opened merge input filename exactly once. Duplicate filenames are ambiguous.")
            }
            var picks: [PageSelection] = []
            for name in names {
                guard let document = inputs.first(where: { $0.title == name }) else { throw PagesInputError("Input File Order must name each selected PDF exactly once.") }
                let source = document.model.snapshot; register(source)
                if source.sessionID != primary.sessionID { sources.append(source) }
                picks.append(try selection(sourceRanges[source.sessionID] ?? "1-\(source.pageIDs.count)", source))
            }
            command = .merge(sources: picks); orders = [picks.flatMap { $0.range.pageIDs }]
        case .move:
            let picked = try selection(range, primary), destination = try other(), position = try at(destination.pageIDs.count)
            let removed = Set(picked.range.pageIDs)
            guard destination.sessionID != primary.sessionID, removed.count == picked.range.pageIDs.count, removed.count < all.count else {
                throw PagesInputError("Move needs distinct source pages, a different opened document, and at least one remaining source page.")
            }
            command = .move(source: picked, destination: try binding(destination), at: position)
            orders = [all.filter { !removed.contains($0) }, Array(destination.pageIDs.prefix(position)) + picked.range.pageIDs + Array(destination.pageIDs.dropFirst(position))]
        }
        guard sources.count <= 8, sources.reduce(0, { $0 + $1.pageIDs.count }) <= 1_000,
              orders.reduce(0, { $0 + $1.count }) <= 1_000 else { throw PagesInputError("This operation exceeds the current worker's 1,000-page or eight-input limit.") }
        try command.validate()
        let review: String
        switch operation {
        case .extract, .split:
            review = "Export only. The working document stays unchanged. Each part needs its own Save As selection and result. Earlier completed copies remain if a later part fails or is cancelled."
        case .move:
            review = "Both working revisions commit together or neither does. Selected pages leave the source working copy and are copied into the destination working copy. Each optional Save As has a separate result; published files cannot be rolled back."
        default:
            review = "Apply changes the private working copy. Save As creates a separate new file. Delete and replace exclude the selected pages from that new revision; crop changes the visible page boundary, not hidden content."
        }
        return .init(command: command, sources: sources, orders: orders, references: references,
            review: review + " Original files stay unchanged. Unproved outline, link, form, annotation, signature or resource preservation blocks the operation; no loss override is offered.")
    }

    func cancel() {
        if busy { cancellationRequested = true; task?.cancel() }
        else {
            let hadPreview = plan != nil
            invalidate()
            status = hadPreview ? "Cancelled. No page revision was committed." : "No pending page operation."
        }
    }
    func dismiss() { guard !busy else { cancel(); return }; visible = false; invalidate() }

    func chooseInput(window: ReaderWindowState) {
        guard !busy else { return }
        if operation == .merge && inputIDs.count >= 8 { error = "Choose at most eight merge inputs."; return }
        run {
            guard let document = await window.choosePagesInput() else { return }
            self.add(document)
            self.fileOrder = self.inputIDs.compactMap { id in window.pagesDocuments.first { $0.model.snapshot.sessionID == id }?.title }.joined(separator: ",")
        }
    }
    func chooseMoveOutput(window: ReaderWindowState, destination: Bool) {
        guard !busy, let plan else { return }
        run {
            let source = destination ? plan.sources.last! : plan.primary
            guard let output = await window.choosePagesOutput(title: source.titleForUI,
                review: "Select an optional new-copy destination for this document. Apply commits both working revisions together. Each selected output publishes independently and has its own result."), self.plan?.bindings == plan.bindings else { return }
            if destination { self.destinationOutput = output } else { self.sourceOutput = output }
        }
    }
    func apply(window: ReaderWindowState) {
        guard !busy, let plan, operation != .extract, operation != .split else { return }
        let sourceOutput = sourceOutput, destinationOutput = destinationOutput
        run {
            guard let service = window.application.service, !window.application.requiresRecovery,
                  window.application.beginCommand() else { self.error = "The document service is busy or needs explicit recovery."; return }
            defer { window.application.admission.end() }
            do {
                try self.check(plan, window: window)
                let id = UUID()
                if case .move(let selection, let destination, let at) = plan.command {
                    let result = try await service.movePages(.init(operationID: id, source: selection, destination: destination,
                        at: at, sourceOutput: sourceOutput, destinationOutput: destinationOutput))
                    self.status = "Both page revisions committed"
                    for occurrence in result.transaction.movedOccurrences {
                        if let reference = self.references[occurrence.sourcePageID] {
                            self.references[occurrence.destinationPageID] = reference
                        }
                    }
                    for publication in result.publications {
                        let name = plan.sources.first { $0.sessionID == publication.sessionID }?.titleForUI ?? "PDF"
                        let text: String
                        if publication.receipt != nil { text = publication.failure == nil ? "New copy published" : "Copy exists; inspection required" }
                        else if publication.selectionID == nil { text = "Working revision committed; Save As not requested" }
                        else { text = "No confirmed publication: " + self.message(publication.failure ?? OperationError(code: .verificationFailed)) }
                        let selected = [sourceOutput, destinationOutput].compactMap { $0 }.first { $0.id == publication.selectionID }
                        let outputName = selected?.selectedURL.map { " → " + $0.lastPathComponent } ?? ""
                        self.appendOutcome(name + outputName + ": " + text)
                        if let error = publication.failure { window.application.recordFailure(error) }
                    }
                    if let failure = result.postCommitFailure { self.error = "Both private revisions committed. " + self.message(failure); window.application.recordFailure(failure) }
                    await self.refresh(result.sessions.map(\.sessionID), window: window)
                    self.invalidateKeepingOutcome()
                } else {
                    let result = try await service.pages(plan.request(id: id))
                    self.adoptReferences(result.mapping)
                    self.status = result.session == nil ? "No page revision committed" : "Page operation committed"
                    if let failure = result.failure { self.error = "The working revision committed. " + self.message(failure); window.application.recordFailure(failure) }
                    self.appendOutcome(plan.primary.titleForUI + ": " + self.status + (result.failure == nil ? "" : "; inspection required"))
                    if let session = result.session { await self.refresh([session.sessionID], window: window) }
                    self.invalidateKeepingOutcome()
                }
            } catch { self.error = self.message(error); window.application.recordFailure(error) }
        }
    }
    func export(window: ReaderWindowState, part: Int? = nil) {
        guard !busy else { return }
        if plan == nil { preview(window: window) }
        guard let plan else { return }
        let command: PageCommand
        if let part, case .split(let groups) = plan.command, groups.indices.contains(part) { command = .split(groups: [groups[part]]) }
        else if case .extract = plan.command { command = plan.command }
        else { return }
        run {
            let outputPages = part.flatMap { plan.orders.indices.contains($0) ? plan.orders[$0] : nil } ?? plan.orders[0]
            let references = outputPages.prefix(6).map { plan.references[$0] ?? "?" }.joined(separator: ",")
            let review = "Export \(outputPages.count) ordered page occurrences from \(plan.primary.titleForUI). First references: \(String(references.prefix(240))). See the organizer for the complete literal order. The working document stays unchanged. Unproved preservation blocks export. Earlier exported parts remain if this part fails or is cancelled."
            guard let output = await window.choosePagesOutput(title: plan.primary.titleForUI,
                name: part.map { "part-\($0 + 1).pdf" }, review: review), let service = window.application.service,
                  window.application.beginCommand() else { return }
            defer { window.application.admission.end() }
            do {
                try self.check(plan, window: window)
                let result = try await service.pages(plan.request(id: UUID(), command: command), output: output)
                let label = part.map { "Split part \($0 + 1) exported" } ?? "Pages exported"
                if result.publication != nil {
                    self.status = result.failure == nil ? label : label + "; inspection required"
                    self.appendOutcome((output.selectedURL?.lastPathComponent ?? "PDF") + ": " + self.status)
                }
                if let failure = result.failure { self.error = self.message(failure); window.application.recordFailure(failure) }
            } catch {
                self.error = self.message(error)
                self.appendOutcome((output.selectedURL?.lastPathComponent ?? "PDF") + ": No confirmed export result. Inspect the selected destination before choosing another new name.")
                window.application.recordFailure(error)
            }
        }
    }
    private func appendOutcome(_ outcome: String) {
        if outcomes.count == 128 { outcomes.removeFirst() }
        outcomes.append(outcome)
    }
    private func run(_ operation: @escaping @MainActor () async -> Void) {
        guard task == nil else { return }
        busy = true; cancellationRequested = false; error = nil; status = ""
        // Terminal outcomes remain until the user explicitly starts a new action.
        task = Task { @MainActor in
            defer {
                self.busy = false; self.task = nil; self.cancellationRequested = false
                if self.status.isEmpty { self.status = self.error == nil ? "Ready." : "Action ended. Review the reported result before another action." }
            }
            await operation()
        }
    }
    private func check(_ plan: PagesPlan, window: ReaderWindowState) throws {
        try Task.checkCancellation()
        guard window.active?.model.snapshot.sessionID == plan.primary.sessionID else { throw OperationError(code: .revisionConflict) }
        for source in plan.sources {
            guard window.pagesDocuments.first(where: { $0.model.snapshot.sessionID == source.sessionID })?.model.snapshot == source else {
                throw OperationError(code: .revisionConflict)
            }
        }
    }
    private func adoptReferences(_ map: PageMapping) {
        for row in map.rows { if let label = references[row.sourcePageID] { references[row.destinationPageID] = label } }
    }
    private func refresh(_ ids: [SessionID], window: ReaderWindowState) async {
        // Post-commit reconciliation must run even after a late cancellation.
        await Task { @MainActor in
            for id in ids {
                guard let document = window.application.existing(session: id)?.1 else { continue }
                do { try await document.model.refresh(); await document.refreshAfterPagesCommit() }
                catch { window.show(error); self.error = "The working revision committed; display refresh failed. " + self.message(error) }
            }
        }.value
    }
    private func invalidateKeepingOutcome() { plan = nil; sourceOutput = nil; destinationOutput = nil }
    private func message(_ error: any Error) -> String {
        if let input = error as? PagesInputError { return input.message }
        if error is CancellationError || (error as? OperationError)?.code == .cancelled { return "Cancelled. Check the reported committed revisions and completed copies before another action." }
        if (error as? OperationError)?.code == .fidelityRequiresReview { return "Preservation could not be proved for this PDF. No unverified output was accepted. The current worker cannot apply a loss override." }
        if (error as? OperationError)?.code == .revisionConflict { return "An input revision changed. Preview the current documents again." }
        return ReaderWindowState.message(for: error)
    }
}
