import Foundation

nonisolated enum PagesOperation: String, CaseIterable, Identifiable, Sendable {
    case reorder = "Reorder", insert = "Insert Copies", replace = "Replace", rotate = "Rotate"
    case crop = "Crop", resize = "Page Size", delete = "Delete", extract = "Extract"
    case split = "Split", merge = "Merge", move = "Move to Document"
    var id: String { rawValue }
}

nonisolated struct PagesInputError: Error, Equatable, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
}

/// Literal one-based input; order and repeated copy occurrences are significant.
/// Bounds are checked before expanding a range, including hostile huge numbers.
nonisolated enum PagesRangeInput {
    static func ordinals(_ text: String, count: Int) throws -> [Int] {
        guard text.utf8.count <= 16_384, count > 0 else { throw invalid }
        var result: [Int] = []
        let parts = text.split(separator: ",", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.count <= 1_000 else { throw invalid }
        for part in parts {
            let ends = part.trimmingCharacters(in: .whitespaces).split(separator: "-", omittingEmptySubsequences: false)
            guard (1...2).contains(ends.count) else { throw invalid }
            func number(_ token: Substring) throws -> Int {
                let value = token.trimmingCharacters(in: .whitespaces)
                guard !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }),
                      let n = Int(value), (1...count).contains(n) else { throw invalid }
                return n
            }
            let first = try number(ends[0])
            let last = ends.count == 2 ? try number(ends[1]) : first
            guard first <= last, last - first + 1 <= 1_000 - result.count else { throw invalid }
            result.append(contentsOf: (first...last).map { $0 - 1 })
        }
        guard !result.isEmpty else { throw invalid }
        return result
    }
    static var invalid: PagesInputError { .init("Choose a nonempty valid page range.") }

    static func permutation(_ text: String, count: Int) throws -> [Int] {
        let values: [Int]
        do { values = try ordinals(text, count: count) }
        catch { throw PagesInputError("Reorder must contain each current page exactly once.") }
        guard values.count == count, Set(values).count == count else {
            throw PagesInputError("Reorder must contain each current page exactly once.")
        }
        return values
    }
}

nonisolated struct PagesPlan: Sendable {
    let command: PageCommand
    /// Primary first; these exact snapshots are the preview's input authority.
    let sources: [DocumentSession]
    let orders: [[PageID]]
    let references: [PageID: String]
    let review: String

    var primary: DocumentSession { sources[0] }
    var literalOrder: String { orders.map { $0.map { references[$0] ?? "?" }.joined(separator: ",") }.joined(separator: "; ") }
    var bindings: [OperationSourceBinding] {
        sources.compactMap { source in source.currentRevisionID.map { .init(sessionID: source.sessionID, revisionID: $0) } }
    }
    func request(id: UUID, command replacementCommand: PageCommand? = nil) throws -> OperationRequest {
        guard let first = bindings.first, bindings.count == sources.count else { throw OperationError(code: .revisionConflict) }
        let request = OperationRequest(operationID: id, sessionID: first.sessionID, expectedRevisionID: first.revisionID,
            command: .pages(command: replacementCommand ?? command), idempotencyKey: id, additionalSources: Array(bindings.dropFirst()))
        try request.validate()
        return request
    }
}
