# Failure, cancellation and explicit recovery

## Current bounded T023 harness evidence

The implemented test-only foundation harness now executes real supported edits through signed worker inspection, exact permission/source/revision admission, independent throwing validation and app-only new-copy publication/readback. It holds the actual scheduler reservation through validation, actual atomic publication, destination readback and owned cleanup. Queued/active/late cancellation, preserved committed outputs, malformed/stale/tampered input/stage, exact collision/alias refusal, real post-write cooperative cancellation, and stalled native rollback/close recovery are exercised rather than inferred from separate mocks.

For native failure, the test harness retains the sole operation's owned descriptors/stage while the client is not drained, observes real worker termination, and requires an explicit client recovery plus checked owned cleanup before admitting a fresh edited-PDF request. Old queued work is retired, not replayed. This is current-session test composition of existing services, not a persistent recovery registry or new shipping UI. Existing application deadlines and source/file authority are unchanged.

The former DEBUG arm/observe race was reproduced with an actual held signed-control reply and fixed with a per-transfer pending-arm gate. A separate termination-test assumption now waits for actual old-channel failure instead of treating a one-way termination message as a synchronous death acknowledgement. RED and GREEN receipts remain archived; the independent lifecycle review found no substantiated High/Medium on the exact source hashes.

Observed results: 14/14 focused harness/race tests passed; the final entire non-UI bundle passed 917 expanded executions with 9 owner-retired/deferred skips, 0 failed and 0 not run. The aggregate scheme remains Failed because the single bootstrap UI test was canceled at launch under an observed locked screen. No UI assertion, actual panel/TCC flow or full-suite PASS is inferred. Final normal app/standalone+embedded worker closed profiles, Hardened Runtime, strict signatures and matching worker bytes were separately verified after a normal rebuild/re-embed.

Evidence and exact limits: `Qualification/FoundationExit.md`, `Evidence/T023/implementation/`. T023 is accepted for the owner-approved bounded foundation harness after both exact-source independent reviews found no substantiated High/Medium. This is not ordinary UI/panel/TCC or whole-release acceptance. The integrated stage-tamper negative proves receipt/hash gating; a separate semantic negative and static mandatory-call review do not behaviorally isolate the semantic validator's pipeline callsite. That limitation remains explicit. Earlier blocked-run guidance below is preserved as historical context where superseded by the approved harness boundary and this execution evidence.

## Existing contract and historical initial attempt

**Owner-approved T023 boundary (2026-11-13):** a bounded foundation harness may qualify T023 using authorized synthetic inputs/destinations. Ordinary production UI and user-operated panel/TCC acceptance remain downstream with T024/T029 and owning story exits. This resolves the sequencing decision requested by the earlier qualification attempt, not the failed full-scheme test or the missing composed edit/publication and serial-reservation proofs. No file-safety, privacy or explicit-recovery rule below is waived.

**Current status:** foundation services/qualification harnesses only. Ordinary document UI is not delivered; T023 remains blocked. This document describes the existing contract and observed bounded checks, not a new crash-recovery implementation or user-guide claim that the bootstrap app edits PDFs.

## Saving and original-file protection

LDUPdf's approved workflow is Open → Edit → **Save As a distinct new copy**. The unsandboxed host uses ordinary explicitly selected URLs and macOS filesystem permissions/TCC; the PDF worker remains independently sandboxed and receives read-only input/private-stage descriptors, never final-destination authority.

- Originals and every existing destination remain untouched, including aliases, symlinks and hard links. Choose a new filename after a collision; do not confirm replacement.
- Only independently validated, actual private-stage bytes may reach the parent publisher. Incomplete or unverifiable output is not a completed document.
- Before publication, cancellation/error leaves no published output and cleans only operation-owned private work within its authority. Report cleanup uncertainty honestly.
- If publication has already completed, a late cancellation may return the actual committed output receipt. Do not delete a user output to make cancellation look atomic.
- If a save outcome is uncertain, inspect the destination and select a new name before requesting another save. Never automatically retry publication, overwrite, restore or remove user files.
- In-place replacement, original backups, persistent publication journals/readback grants and custom crash-resume/reconciliation are **deferred**. Existing legacy value types/tests do not reactivate them. Private originals/revisions can contain sensitive data; a sanitized export does not sanitize retained originals or prove secure media erasure.

## Sole worker and current-session queue

There is one signed worker connection and one active native operation. Additional requests wait in the bounded app-side queue or receive busy; batch inputs are serial. `OperationScheduler` has an injected whole-operation executor rather than a parallel engine or default producer. Its reservation must last through worker execution, independent validation, parent publication and cleanup.

Cancellation requests are not drain certificates. A raw RPC returning early, elapsed timer or cancelled Swift task does not prove the native job stopped or that descriptors can be reused. Cooperative cancellation waits for qualified cleanup; the watchdog bounds unresponsive execution/cleanup using the existing lifecycle owner.

Worker loss ends the active operation and enters recoveryRequired. Stop dispatch; do not replay the failed command or run old queued requests. A user explicitly chooses recovery/reopen/retry. Recovery must establish that prior work can no longer execute and revalidate selected source, revision, permissions and a fresh non-existing destination. Old pending work is retired; only new operation/idempotency identities may execute. Stale callbacks must not commit a revision or publish output.

The runtime service API can recover explicitly; an automatic recovery/replay UI is neither implemented nor authorized here. A busy/failed recovery means keep the queue stopped, not open another worker or widen file permissions.

## Actionable failure handling

| Outcome | Required response |
|---|---|
| permissionDenied / accessRevoked / destinationUnavailable | Explain unavailable access; ask for explicit reselection or another destination. Do not scan parents, add a host grant broker, request Full Disk Access or broaden worker authority. |
| sourceChanged / revisionConflict | Discard the stale candidate, retain the unchanged original, reopen/reselect or request a fresh edit against the current revision. No best-effort replay. |
| nameCollision | Preserve source and existing destination; choose a new filename. |
| diskFull | Stop; identify incomplete/unpublished work honestly. Retry only on a new explicit user request after storage is available. |
| fidelityRequiresReview / verificationFailed | No success or publication. Explain the unqualified preservation/loss condition; explicit required loss review must bind the exact revision/output. No silent raster fallback or comparator weakening. |
| workerCrashed / recoveryRequired | Stop pending dispatch and preserve a safe redacted error; explicit qualified recovery/reopen, then a new request. An early returned RPC is not native drain. |
| cancelled | Report cancelled/incomplete versus actually committed outputs separately; never aggregate a partial batch as complete. |

Diagnostics must use stable redacted errors/IDs, never document text, paths, credentials or raw NSError payloads. Approved non-document networking does not permit PDF or identifying-data egress; explicit browser/print handoffs are separately disclosed. Offline availability/model-download guarantees are owner-retired.

## T023 execution evidence and limits

On 2026-11-13, the shared scheme ran **913 expanded executions: 903 passed, 1 failed, 9 skipped, 0 not run**. Distinct method/result summary: 752 total, 742 passed, 1 failed, 9 skipped. The nine skips are eight owner-deferred authoring cases plus the retired offline-first method; none is privacy or feature-success evidence.

Relevant passing classes in that run:

- `OperationSchedulerTests`: 11, including FIFO, active cancel holding reservation, explicit recovery and no replay.
- `SingleWorkerLifecycleTests`: 9, including signed-worker queue composition and second-request/facade busy admission.
- `SingleWorkerRecoveryTests`: 3, including actual native busy/idle, unknown-loss recovery and stale/late drain behavior.
- `DocumentWorkerClientTests`: 18, including selected descriptor ownership, alias/mode refusal, cancellation and execution/cleanup watchdogs.
- `FoundationStageTests`: 35, including actual verified PDF round-trip/readback → new-copy publication and unpublished corruption/cancel cases.
- `OutputSafetyTests`: 27; `PlainSelectedURLTests`: 5; `ExportCoordinatorTests`: 2. These include source/collision/alias safety, POSIX denial, actual owned cross-volume I/O and private-stage cleanup.

The failed held-result/current-revision redaction method threw workerCrashed. It passed alone afterward without source changes, but the full-scheme/intermittent failure is unresolved. Do not claim it is fixed or erase the failed receipt. No T023 source fix was made. Normal app/worker profiles were restored by an ordinary build/re-embed without changing tested source bytes or weakening entitlements; the initially stale XCTest-injected embedded product remains recorded separately.

Evidence: `Evidence/T023/` contains native summaries/consoles, three complete readable xcresult bundles, parsed class counts, tested-source hashes and final normal-product signatures. `Qualification/FoundationExit.md` records E1/E2 dispositions, owner-accepted T016/T017 exceptions and the blocking end-to-end/selection/TCC/serial-composition gaps. `Evidence/T023/coverage-review.md` is an independent static audit, not executed runtime proof.

Not established: ordinary user-operated PDF Open/Edit/Save As (production UI is downstream), actual TCC decisions, serial whole-edit/publication composition, complete document-egress capture, internal third-party parser RSS ceiling, minimum-platform/resource matrix or release readiness. Do not use separate constituent tests or the non-PDF DEBUG Save-panel receipt to claim those workflows passed.

## Resume boundary

Keep T023 unchecked and T024+ unstarted. Preserve existing dirty/staged/untracked work and all failed receipts. Diagnose the whole-scheme failure; obtain an explicit owner decision on the foundation qualification-seam versus downstream ordinary-UI sequencing before widening implementation. Any future source task repeats the per-task file-simplicity gate and uses tests-first native execution. No user file, signing setting, TCC state or network configuration should be changed to manufacture acceptance.
