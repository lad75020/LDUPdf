# Single-worker migration — T099

**Reviewed baseline:** 2026-11-11. Active feature: `specs/001-macos-pdf-editor`. This is a source inventory and migration plan, not a passing implementation or permission to retain the old multi-worker acceptance contract.

## Target boundary

**Owner simplicity constraint:** Keep all file handling as simple as possible while enabling the app to open and edit a file. Prefer standard macOS selection/document/save APIs and the smallest operation-specific implementation. Do not add general file-access, coordination, monitoring or recovery frameworks merely to satisfy prototype machinery. Retain the checks necessary to avoid corrupting or silently overwriting the original; reassess custom infrastructure before expanding it.

Explicit Open selection → minimum read-only source access/snapshot → **one worker, one operation** → private stage → app validation → user-authorized publication. Batch inputs run serially. One client owns one connection and one active request; another request waits app-side or reports busy. Use a small `idle/running/recoveryRequired` lifecycle, not a renamed general permit broker. Expensive file/native work stays on the dedicated executor, never MainActor.

On worker failure, stop the operation and dispatch, reject stale callbacks and keep incomplete stages unpublished. The user explicitly chooses recovery/reopen/retry. Do not automatically replay mutations. A potentially committed publication must be reconciled from its journal and destination readback before another output attempt. Retained security bookmarks are optional for explicit reopen; ordinary selection must not require them. PDF page bookmarks remain a separate reader feature.

## Verified source inventory and T012 disposition

Paths below are under `Native/LDUPdf/`. File existence and suite names were inspected; none of these dispositions has been applied to Swift source by T099.

| Current source | Migration disposition |
|---|---|
| `LDUPdf/Application/AppNativeWorkAdmission.swift` | Retire the global/local multi-owner permit gate, reverse broker, recovery waiters, grant/receipt state and kqueue lifetime monitor; do not port them into the single-operation client. |
| `LDUPdf/Application/GlobalAdmissionQualificationRunner.swift` | Retire this multi-worker/lifetime-monitor-specific diagnostic after preserving historical evidence. |
| `LDUPdf/Application/DocumentWorkerClient.swift` | Replace the pool and reverse binding with one owned connection, one active request and explicit failure recovery. Preserve exact request/reply correlation, source/stage FD ownership and exactly-once terminal cleanup. |
| `LDUPdf/Domain/OperationValues.swift` | Remove only obsolete `NativeWorkerAdmissionXPC`/`AppNativeAdmissionXPC`, global binding/grant/quiescence/challenge DTOs and their dedicated probes. Preserve the canonical operation/transport values, schema validation and stable errors; no alternate engine request model. |
| `LDUPdf/E1QualificationClient.swift` | Remove reverse-broker setup; route the diagnostic through the sole-worker lifecycle without changing native library/fidelity claims. |
| `LDUPdfDocumentWorker/LDUPdfDocumentWorker.swift` | Remove `ReceiverNativeAdmission`/`ReceiverNativePermit` and uncertified-receipt process retirement. Retain signature-constrained service admission, narrow foreign ownership, safe native cancellation and refusal of unimplemented producers. |
| `LDUPdfDocumentWorker/WorkerService.swift`, `NativeExecutionLane.swift` | Retain one native lane and one active operation, strict actual FD/source/stage checks and bounded watchdog through actual cleanup; remove global grants, cross-owner queues and private quiescence certificates. |
| `LDUPdfDocumentWorker/ReceiverCapabilities.swift` | Preserve regular-file/read-only-source/writable-private-stage checks, actual identity/hash checks, unsafe-alias refusal and exact-once close handling. Do not truncate a stage whose rollback authority cannot be verified. |
| `LDUPdfDocumentWorker/main.swift`, `LDUPdfDocumentWorkerProtocol.swift` | Keep service code-signature requirements and the small normal transport; remove reverse-admission registration and architecture-only diagnostic selectors. No new entitlement or XPC target. |
| `LDUPdf/Infrastructure/FileAccess/FileGrantStore.swift` | Preserve accepted selected-resource safety. Ordinary operation-scoped selection is the baseline; retained reopen remains optional. No new general access manager or grant widening. |
| `LDUPdf/Infrastructure/Persistence/SessionStore.swift` | Preserve accepted immutable revisions, stable page identity, journals and atomic commits; not a target for concurrency framework replacement. |
| `LDUPdf/T010GrantQualificationRunner.swift` | Adapt only the diagnostic's client call if necessary. Preserve provenance of signed local-file evidence; never count old results as proof of the changed transport. Keep explicit invocation/no automatic picker. |

## Test inventory: retire architecture, retain safeguards

- `GlobalNativeAdmissionTests.swift`: replace the multi-logical-worker/permit-ownership harness with direct sole-client admission tests; preserve its historical RED/GREEN receipts, not its obsolete pool contract.
- `GlobalNativeTransportTests.swift`: remove reverse-ABI/grant/quiescence assertions with the retired protocol. Port relevant invalidation, late-reply, cleanup and private-stage behaviors into single-worker lifecycle tests.
- `GlobalNativeRecoveryTests.swift`: retire monitor cancellation-queue, grant-delivery, and distinct-helper-PID tests. Preserve hard-link rollback refusal and explicit recovery/no automatic retry as single-worker scenarios. No distinct-PID or reverse-receipt qualification is required by the refined spec.
- `DocumentWorkerClientTests.swift`: retain actual byte transfer, FD roles/identity/hash/alias checks, malformed-wire refusal, mutation refusal, borrowed originals/owned duplicates, late callback cleanup and cancellation/watchdog coverage. Replace two-client/two-slot/mixed-connection budget assertions with one active operation and busy/app-queued second-request assertions. Automatic fresh-work recovery must become user-initiated recovery, not a hidden retry.
- `DependencyQualificationTests.swift`: preserve public native lifecycle, invalid/malicious input, script/network denial, safe cancellation and unresponsive-worker containment. Adapt connection-count assumptions to one worker and make subsequent recovery an explicit test action; do not claim old qualification automatically covers new routing.
- `WorkerTransportContractTests.swift`, `FileGrantStoreTests.swift`, source-safety cases and `SessionStoreTests.swift`: preserve shared value/file/revision integrity assertions unless a narrowly reviewed interface change requires mechanical updates. Never weaken an alias/hash/permission failure to make migration pass.
- `OutputSafetyTests.swift`: retain private-stage, collision, replace-consent, source-change, publication interruption/readback and redacted diagnostic cases. Later publisher cases remain future T013 work, not passing tests today.

Architecture-specific tests may be removed/replaced because the owner removed that architecture. Tests protecting document integrity may not simply be deleted. Retain dated failure/qualification artifacts separately; no private user data or opaque bookmarks enter reports.

## Dependency-ordered implementation

1. **T099 (documents/inventory):** reconcile research, data model, operation contract and quickstart; verify refined traceability/DAG and this inventory. No Swift edits, builds or new runtime acceptance.
2. **T012 RED:** define the small lifecycle and authored single-worker tests in an isolated source-only lane. Parent compiles/runs canonical tests and retains genuine behavioral RED. Cases: second request cannot enter; serial operation success; balanced descriptor cleanup; cooperative cancellation; failure enters recoveryRequired; requests stay stopped until explicit recovery; stale callback cannot complete a new request; malformed input/unsafe stage never publishes.
3. **T012 GREEN:** remove obsolete broker/pool/monitor code together with obsolete setup; implement only the small single-worker client/lane. Keep the UI responsive and watchdog bound to actual execution/cleanup, not app queue waiting. No source-side build, target regeneration or entitlement expansion in delegated lanes.
4. **T012 verification:** execute the affected native suites and a signed sandboxed smoke test with actual descriptors/byte hashes, cancellation, failure and explicit recovery. Report pass/fail/skip/not-run exactly. Independent review checks that old global coordination has really been removed and file protections remain. New worker startup is user-triggered recovery, never replay of the failed mutation.
5. **T013/T014:** only after T012 passes, implement private staged validation/publication and the simple serial queue/batch ledger, preserving uncertain-commit readback and user-authorized recovery. T023/FoundationExit/story/release gates remain separate.

## Current limitations and non-goals

The existing source is not migrated and is not regression-safe. Prior global-remediation failures and the last untested helper-exit experiment are history to replace, not a mandate to keep repairing the old design. T001–T011 retain bounded prior evidence; T012 stays unchecked. No Git reset, force cleanup, branch change, entitlement/dependency update, automatic credential access or deletion of unrelated files is part of this migration. `.gitignore` already covers the detected Swift/C++ build products and local secrets; no extra tool-specific ignore file was needed.

The active companion documents now agree on ordinary selected access, optional reopen, private staging, serial batches and explicit failure recovery. Format coverage, permission preflight, source preservation, offline/privacy, accessibility and independent PDF output verification have not been reduced. Document consistency is not runtime acceptance.


## Current bounded migration acceptance — T100/T013

The above T099 source inventory is historical, not the current runtime state. The owner-approved unsandboxed main app and independently sandboxed worker are implemented. T100/T013 acceptance is recorded in `Documentation/Evidence/Resume17/t100-t013-acceptance.json`: 294 current unit/integration passes, normal signed/hardened app/helper boundary, manual same-volume synthetic Save and owned cross-volume API test, no source/existing-file overwrite, no normal-path security-scope/bookmark registry and two no-blocker static reviews. Replacement/backups/publication journals/persisted readback authority/custom crash recovery are deferred; do not revive the earlier journal-reconciliation or mandatory-scope descriptions. Private immutable session-revision persistence and explicit single-worker failure recovery remain separate, accepted components.

T014 is next. PDF producer qualification (T015 onward), FoundationExit, complete editor UI, privacy/resource/power-loss matrices and notarization are not accepted by these service-level results.
