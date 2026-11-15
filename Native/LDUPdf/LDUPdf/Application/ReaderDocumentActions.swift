import Foundation

extension ReaderDocumentService {
    /// Every closure reaches this SAME service, client and canonical store. The
    /// service never retains the model, so there is no model/service owner cycle.
    func actions(session: SessionID) -> DocumentSessionActions {
        DocumentSessionActions(
            snapshot: { try await self.snapshot(session: session) },
            query: { try await self.query($0) },
            bookmark: { try await self.bookmark($0) },
            saveCopy: { try await self.saveCopy(session: $0, revision: $1, selection: $2, operationID: $3) },
            close: { try await self.close(session: $0, operationID: $1) },
            recover: { try await self.recover(operationID: $0) },
            undo: { try await self.undo(session: $0, revision: $1, redo: $2, operationID: $3) },
            cancel: { await self.cancel($0) },
            editor: { try await self.editor(session: $0, revision: $1, input: $2, operationID: $3) })
    }
}

