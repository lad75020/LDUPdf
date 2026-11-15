# T014 operation scheduling contract

Status: bounded T014 service acceptance after observed execution and no-blocker focused review (`deleg_fd5c3fa3`). Evidence: `Evidence/Resume17/t014-validation.json`.

## Scope and ownership

`OperationScheduler<Output: Sendable>` is a current-application-session actor using the canonical `OperationRequest`. It owns explicit FIFO admission, one active executor task, bounded local events/results and cancellation/recovery state. It does not open files, acquire grants, create PDF output, manage native handles or manufacture verified receipts. There is no default executor, durable registry, auto-replay or new dependency.

The injected whole-operation executor must validate current revision, selected access, permissions and destination at actual dispatch, then own worker → verification → publication and cleanup. T015 owns normal producer/preflight integration. Output should be a small typed existing result/receipt, not document bytes.

## Bounds

Defaults: 8 active-plus-queued operations, 128 lifetime admissions/results and ID fences, 32 retained events per operation. Configurable ranges: in-flight1…64, retained at least in-flight and at most4096, events8…128. Completed results and operation/idempotency IDs are not silently evicted: full retention refuses admission. This scheduler must not be replaced to bypass recovery or replay fences. Event snapshots retain a bounded suffix and expose the count of dropped earlier events; terminal truth is retained separately and remains the final event.

## Ordering, progress and cancellation

- FIFO means order of actor admission, not the external arrival order of concurrent callers. State is reserved before suspension; the actor itself is not assumed FIFO.
- Updates are token-bound, monotonically sequenced and phase-correlated. Unknown totals stay unknown; regressions, invalid totals, old phases and late/terminal callbacks are refused.
- Queued cancellation never invokes the executor. Active/caller cancellation requests cancellation but does not declare the pipeline drained. One waiter per request is bounded by admission capacity.
- A real successful result remains successful after late cancellation. The scheduler never removes or republishes a user output.

## Drain and explicit recovery

`.drained` is a contract that the whole pipeline is quiescent and the existing client has no recovery latch—not a synonym for a returned RPC or cancelled task. Unknown throws, worker failure and `.recoveryRequired` stop dispatch. Pending work remains cancellable. Only an explicit user action may call `recoverAfterUserAction`; successful qualified recovery retires old pending work instead of replaying it. Fresh operation and idempotency IDs and live validation are required. Close cancels work and awaits executor return; its Boolean does not fabricate native drain.

## Observed verification

The separately compiled RED stub produced 11 executed failures. All 11 scheduler behavior cases then passed. A fixture correction used standalone expectations for requests intentionally never started; no behavioral assertions were removed.

Two added tests compose the scheduler with the actual signed worker and actual descriptor/native canaries: a second operation remains queued until the prior transfer drains; an early cancelled RPC with retained handles latches the scheduler, premature recovery fails, the late response drains once, old queued work is retired, and a fresh explicit request succeeds. These are transport/lifecycle canaries, not ordinary PDF producer results.

The combined 307 current unit/integration cases passed with no failures, skips or not-run cases. Normal main/worker signatures, Hardened Runtime and the unsandboxed-main/sandboxed-worker boundary were reverified after testing. Full UI, PDF fidelity/producer qualification, FoundationExit and release/notarization remain separate gates.

## Review boundary

The independent reviewer found no concrete blocker in the bounded policy. Its executor drain contract remains mandatory; there is no normal PDF adapter in T014. The two subsequent parent-run native composition cases qualify transport/cancellation/drain behavior only, not document-production fidelity. Optional extra regressions for pre-entry cancellation, simultaneous second waiters and multi-item close were not treated as blockers or silently claimed executed.
