import Foundation
import Synchronization

/// One process-wide reservation covers E1 or a descriptor job through actual
/// cleanup. All native init/run/teardown uses this dedicated queue.
nonisolated enum NativeExecutionLane {
    static let queue = DispatchQueue(label: "com.lad75020.LDUPdf.qualification-native")
    private nonisolated struct State {
        var owner: UUID?
        var scheduled = false
        var active: UUID?
        var maximumActive = 0, maximumRaster = 0
        var poisoned = false
    }
    private static let state = Mutex(State())
    static func recoveryIdle() -> Bool {
        state.withLock { $0.owner == nil && $0.active == nil && !$0.scheduled && !$0.poisoned }
    }
    static func reserve(_ id: UUID) -> Bool {
        state.withLock { s in
            guard !s.poisoned, s.owner == nil else { return false }
            s.owner = id; return true
        }
    }
    static func enqueue(_ id: UUID, work: @escaping @Sendable () -> Void) {
        let accepted = state.withLock { s in
            guard s.owner == id, !s.scheduled else { return false }
            s.scheduled = true; return true
        }
        if accepted { queue.async(execute: work) }
    }
    static func end(_ id: UUID) {
        state.withLock { s in if s.active == id { s.active = nil } }
    }
    static func begin(_ id: UUID) -> Bool {
        dispatchPrecondition(condition: .onQueue(queue))
        return state.withLock { s in
            guard !s.poisoned, s.owner == id, s.active == nil else { return false }
            s.active = id; s.maximumActive = max(s.maximumActive, 1); return true
        }
    }
    static func rendered(_ id: UUID) {
        state.withLock { s in if s.active == id { s.maximumRaster = max(s.maximumRaster, 1) } }
    }
    static func release(_ id: UUID) {
        state.withLock { s in
            guard s.owner == id else { return }
            if s.active == id { s.active = nil }
            s.owner = nil; s.scheduled = false
        }
    }
    static func poison() { state.withLock { $0.poisoned = true } }
    static func snapshot() -> (active: Int, maximumActive: Int, maximumRaster: Int, pending: Int) {
        state.withLock { ($0.active == nil ? 0 : 1, $0.maximumActive, $0.maximumRaster, $0.owner == nil ? 0 : 1) }
    }
}
