import Foundation
import Testing
@testable import LDUPdf

@Suite("T082 print preview admission and print permission")
nonisolated struct PrintTests {
    @Test(arguments: [1, 2])
    func printAdmitsBoundOrderedRangesAndSettings(documentCount: Int) throws {
        let wire = try T082RequestWire(multipleSources: documentCount == 2)
        let first = try selection(wire.primary, [.init(rawValue: T082RequestWire.id(812)), wire.page])
        let second = try selection(wire.secondary, [.init(rawValue: T082RequestWire.id(813))])
        let sources = documentCount == 1 ? [first] : [first, second]
        let settings: [String: Any] = [
            "copies": 2, "paper": "iso-a4", "orientation": "landscape", "pagesPerSheet": 2
        ]
        func preview(_ selections: [[String: Any]], settings: [String: Any]) -> [String: Any] {
            let payload: [String: Any] = ["selections": selections, "settings": settings]
            return ["print": payload]
        }
        guard try wire.admits(preview(sources, settings: settings),
                              named: "Print preview with \(documentCount) authorized binding(s)") else { return }

        let unbound = OperationSourceBinding(sessionID: wire.primary.sessionID, revisionID: wire.secondary.revisionID)
        var stale = sources
        stale[0]["source"] = try T082RequestWire.object(unbound)
        try wire.refuses(preview(stale, settings: settings), "unbound revision")
        try wire.refuses(preview([], settings: settings), "empty print selection")
        var emptyRange = sources
        emptyRange[0]["pageIDs"] = try T082RequestWire.object([PageID]())
        try wire.refuses(preview(emptyRange, settings: settings), "empty page range")

        for (key, value) in [("copies", 0 as Any), ("pagesPerSheet", -1 as Any), ("orientation", "sideways" as Any)] {
            var invalid = settings
            invalid[key] = value
            try wire.refuses(preview(sources, settings: invalid), "invalid \(key)")
        }
        var bypass = settings
        bypass["submitWithoutReview"] = true
        try wire.refuses(preview(sources, settings: bypass), "preview settings cannot authorize handoff")
    }

    @Test func currentPrintAuthorizationDistinguishesUnlockedAllowedLockedAndRestricted() throws {
        func snapshot(locked: Bool, role: AuthenticatedRole, printing: Bool) -> PermissionSnapshot {
            .init(encrypted: true, locked: locked, authenticatedRole: role, canCopy: true,
                  canEdit: false, canAnnotate: false, canFill: false, canSign: false, canPrint: printing)
        }

        try snapshot(locked: false, role: .user, printing: true).authorize(.print)
        #expect(throws: OperationError(code: .passwordRequired)) {
            try snapshot(locked: true, role: .none, printing: true).authorize(.print)
        }
        #expect(throws: OperationError(code: .authenticationFailed)) {
            try snapshot(locked: false, role: .none, printing: true).authorize(.print)
        }
        for role in [AuthenticatedRole.user, .owner] {
            #expect(throws: OperationError(code: .permissionDenied)) {
                try snapshot(locked: false, role: role, printing: false).authorize(.print)
            }
        }
    }

    private func selection(_ source: OperationSourceBinding, _ pages: [PageID]) throws -> [String: Any] {
        ["source": try T082RequestWire.object(source), "pageIDs": try T082RequestWire.object(pages)]
    }
}
