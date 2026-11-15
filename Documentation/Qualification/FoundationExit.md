# T023 — Foundation exit qualification

## Current implementation execution — 2026-11-13

All `implementation/*` evidence references in this section are relative to `Documentation/Evidence/T023/`, not this qualification directory.

**T023 PASS — bounded foundation-harness qualification under the owner's explicit approval.** The implemented harness, relevant non-UI regression, final normal signed-product profile and two exact-source independent reviews are reconciled. Both reviews found no substantiated High/Medium within scope; the semantic-negative limitation below is retained. T023 is checked complete for this bounded foundation exit, not for downstream UI or release acceptance. Ordinary production UI/panel/TCC remains downstream; the aggregate scheme is **not** green because the bootstrap UI test was interrupted under a locked screen. The earlier blocked attempt below is retained as history, not the current list of unresolved harness work.

### Implemented and actually exercised

`Native/LDUPdf/LDUPdfTests/Integration/T023FoundationHarnessTests.swift` contains a DEBUG-only, synthetic-fixture harness, not new shipping document infrastructure. It composes selected ordinary URLs, exact source/revision binding, real signed inspection/edit, actual permission/preflight, an independent throwing edit-aware validator, parent-only `ExportCoordinator`/`OutputPublisher` new-copy publication, independent final PDF readback and checked operation-owned stage cleanup before scheduler drain. Source bytes never supply the candidate output; the actual worker stage and receipt do. Only three test helper visibility prefixes changed in `ContentQualificationTests.swift`; existing test bodies/oracles and the production comparator remain unchanged.

Native focused selection: **14 passed / 0 failed / 0 skipped / 0 not run** (`implementation/expanded-focused-green.xcresult`): 13 harness methods plus the arm-control race regression. Tests cover:

- Real supported text edit with final text/placement/pixels, untouched page/image/font/resource/metadata checks, unchanged selected source, actual output digest/readback, and exact duplicate-destination refusal.
- Serial real edits at six actual checkpoints: pre-validation, pre-atomic publication, post-atomic/pre-receipt, destination readback, before owned cleanup and after owned cleanup. The next operation stays queued with no second native submission until the whole first pipeline drains; committed outputs are independently checked PDFs.
- Queued cancellation with no dispatch/output; active cancellation before atomic publication with cleanup before a successor; late cancellation retaining the actual committed receipt and output.
- Malformed source, stale revision, actual source mutation, and real produced-stage tamper refusing before artifact/publication. The tamper control first proves the untampered actual stage passes the same throwing verifier.
- Source-path/dot-alias/symlink/hard-link/existing-output collisions and a competing file inserted at the actual last-atomic checkpoint; exact names/identities/bytes remain intact. The first new alias fixture omitted the separating slash in its URL construction and failed; setup was corrected to `/./selected.pdf`, not by weakening admission or expected errors. The failed 12/13 receipt is retained.
- Existing native cooperative post-write cancellation and failure-only stalled rollback/close watchdogs. The queue latches recoveryRequired; actual worker death/drain is observed, owned handles/stages are retained until explicit recovery and checked cleanup, pre-recovery queued work is retired without replay, and a fresh request publishes a real independently verified edit. Failure-only modes are not successful-edit evidence.

### Timing defects reproduced and corrected

The DEBUG arm/observe regression holds a real observation reply before asynchronous arm. Native RED produced the same `workerCrashed` failure category: a healthy transfer was locally invalidated when arm found `controlInFlight` occupied. A per-transfer DEBUG `foundationArmPending` reservation now refuses pre-arm observation with resourceLimit and clears only after the real validated arm acknowledgement; no worker deadline, file authority, replay or production execution policy changed. Native RED 0/1 and GREEN 2/2, including the original held-redaction selector, are archived. This establishes the concrete causal race; it does not retroactively prove every detail of the original intermittent event.

A broader run exposed a separate old test assumption: one-way `terminateForQualification()` was treated as a synchronous death acknowledgement. The corrected test accepts only the original PID while the message is pending, requires actual old-channel workerCrashed within a bounded observation window, then still requires replacement PID, signed busy/idle, explicit recovery, no replay and fresh-request native success. The failed 110/111 receipt and subsequent **111/111 GREEN** are both retained. Independent lifecycle review found no substantiated High/Medium or forbidden assertion weakening on the exact recorded source hashes (`implementation/lifecycle-review.md`).

### Full regression and the UI interruption

The final shared-scheme run timed out at the tool boundary while Xcode was still launching `LDUPdfUITests/testQualificationStatusIsHonest()`. Live GetConsoleOutput showed launch pending; I/O Registry reported IOConsoleLocked and CGSSessionScreenIsLocked true. StopProject stopped only the owned test run. No unlock, TCC, Full Disk Access or system-security change was attempted.

The finalized, copied, readable `implementation/full-scheme-ui-interrupted.xcresult` and enumerated test tree prove:

| Scope | Passed | Failed | Skipped | Not run | Result |
|---|---:|---:|---:|---:|---|
| Entire non-UI bundle, expanded executions | 917 | 0 | 9 | 0 | Passed |
| Entire non-UI bundle, distinct results | 756 | 0 | 9 | 0 | Passed; 765 distinct |
| Bootstrap UI test | 0 | 1 canceled | 0 | 0 | Interrupted at launch; assertions unverified |
| Aggregate shared scheme, expanded | 917 | 1 canceled | 9 | 0 | Failed; **not a full-suite PASS** |

Fresh discovery lists 766 enabled distinct tests, including the single UI method; all 765 non-UI results are accounted for. Twenty-one parameterized methods expand into 182 runs. `implementation/verified-bundle-counts.json` is derived from the actual finalized tree, not a caller-estimated subset. Nine skips remain the eight owner-deferred authoring cases and owner-retired offline case; none is counted as passing. Three un-attributed main-thread runtime warnings remain, so no full responsiveness claim is made. Standalone console extraction from the interrupted archive reported `No console log available`; that failure is retained, and no console text was fabricated. The raw complete result archive, summary and test tree remain available.

This passes the relevant non-UI foundation regression boundary, not ordinary UI acceptance or whole release. Rerun the bootstrap UI selector in an unlocked interactive session; production Open/Edit/Save As/panel/TCC acceptance stays assigned downstream as approved.

### Normal signed products after tests

Native build-for-testing and final normal BuildProject succeeded. The initial normal incremental build again left XCTest authority on the embedded worker; `implementation/normal-incremental-profile.json` preserves that invalid profile. A normal source-byte-unchanged rebuild/re-embed restored exact ordinary profiles; there was no manual resigning or entitlement weakening.

`implementation/normal-final.json` verifies the closed Development Debug profiles, Hardened Runtime and codesign strict verification for host and standalone/embedded worker. Host is unsandboxed with only get-task-allow. Both workers have only app-sandbox and get-task-allow. Standalone/embedded worker executable SHA-256 matches: `ce7a068e34eaecfa867731d795c052634278d301ccee97082f70a15687535b9f`. Final host SHA-256: `46bffb8aab5175321a4bdd3bfaf05843c8deb9ddd18291e5d33853ce3a2a8a55`. Copied normal products were independently strictly verified in `implementation/normal-final-products/`; final source hashes are retained.

Only three prior native/test source files changed (client DEBUG control, recovery-test ordering, test-helper visibility) and two new test files were added. No dependency, worker implementation, Xcode metadata, entitlement or build-setting edit is part of T023. The bundled analysis resource remains a release-cleanup consideration, not hidden by a packaging PASS.

### Remaining boundaries

Independent final harness review (`implementation/harness-review.md`, delegation `deleg_22339fa2`) reviewed exact source SHA-256 `f218a8af9023dc10ecc4b2757962186aab99e9dcc4695df50b3657cd60a071fe` and found no substantiated High/Medium. Exact-source lifecycle review (`implementation/lifecycle-review.md`, `deleg_506a6b56`) independently accepted the arm-slot and termination-observation changes. Parent verified both reviews' hashes against the final tested sources; reviews did not themselves rerun native tests.

Nonblocking oracle evidence limit: the integrated stage-tamper negative fails receipt/hash integrity before reaching the semantic oracle. The separate unchanged-source negative proves the semantic oracle throws, and static review verifies its mandatory throwing pipeline callsite, but these tests do **not** behaviorally isolate that callsite with a valid-receipt semantically wrong producer. Do not claim such a mutation control was executed. No current bypass was found, and no comparator/assertion was relaxed.

T016/T017 owner-accepted exceptions and bounded E2 profiles remain exactly as accepted; this is not universal edit/field visibility, structural-dependency release adoption or arbitrary PDF fidelity qualification. Q0/T090, full Q11/T091 egress attribution, minimum-platform/resource/stress/performance, signing distribution/notarization and final release gates remain downstream. The initial execution's ordinary-UI sequencing decision is resolved by the explicit harness approval, not by claiming UI/TCC passed. No T024+ implementation, source replacement, custom crash recovery, commit or push occurred.

## Initial qualification attempt and preserved evidence

**Owner-approved update (2026-11-13, after the run below):** T023 may qualify through a bounded foundation test harness. The ordinary production user-UI/selection/TCC phase-order blocker is resolved by assigning those observations to downstream T024/T029 and owning story exits, not by counting them as passed. The bounded real-edit→validated→published PDF and whole-operation serial ownership proofs are still required; the full-scheme workerCrashed failure remains unresolved. No other failed-test, predecessor exception, source/no-overwrite/privacy or release gate is waived. Current spec/plan/tasks/contracts/quickstart contain the immediately propagated decision. The earlier run narrative and audit below remain historical evidence; requests there for this particular owner disposition are superseded, not renewed.

**Initial disposition: BLOCKED / task remained unchecked at this attempt.** Native execution on 2026-11-13 produced one full-scheme failure; an isolated pass did not erase it. The existing component tests also do not establish a user-operated PDF Open → Edit → Save As journey or actual TCC decisions. No T024+ work, source-code changes, specification waiver, commit or push is included.

## Scope sanity and baseline

Active pointer: `.specify/feature.json` → `specs/001-macos-pdf-editor`. T023 permits one worker/one operation, ordinary selected URLs in the unsandboxed host, read-only source descriptors, independently sandboxed worker, private verified stages, parent-only distinct-copy publication and explicit failure recovery. Original files and every existing destination must remain unchanged. No replacement, automatic replay, backup/journal, grant broker, monitor or custom crash-recovery framework was added.

The requirements checklist passed: 16 checked, 0 unchecked. `.specify/extensions.yml` registers after_specify/after_plan only; no before_implement/after_implement hooks. Existing `.gitignore` covers the detected Swift/native setup and universal temporary/editor files; no change was needed. Repository is substantially dirty; HEAD is `00009996f5c72bad6d7ff705cc08a69d11fee771`, branch `master`. Tested native-source hashes, including untracked sources, are frozen in `../Evidence/T023/tested-source-hashes.json` (127 files). Final product inspection confirms those source bytes remain unchanged.

Environment observed: arm64 Mac Studio, macOS 27.2.1 (26B131), Apple Swift 6.4.2, Swift 6 language mode and complete strict concurrency. Build settings were read using GetTargetBuildSettings; no settings changed. This is a Development Debug profile, not Release/Developer ID/notarization/minimum-OS qualification.

## Actual build and test receipts

Canonical project: `Native/LDUPdf/LDUPdf.xcodeproj`; shared scheme/test plan `LDUPdf`, destination `My Mac`. Native operations were serialized through BuildProject, GetTestList, RunSomeTests and RunAllTests in existing Xcode window `windowtab-8uNAYJz9mD`.

| Run | Passed | Failed | Skipped | Not run | Evidence under `Documentation/Evidence/T023/` |
|---|---:|---:|---:|---:|---|
| Initial separate headless workspace build-for-testing | — | environment failure | — | no tests executed | `build-headless-failed.txt` |
| Existing Xcode window BuildProject(buildForTesting: true) | build succeeded | 0 build errors | — | — | `build-for-testing-passed.txt` |
| T016 current class | 17 | 0 | 0 | 0 | `t016-summary.txt`, `t016-console.txt`, `t016.xcresult` |
| Full shared scheme, expanded executions | 903 | 1 | 9 | 0 | `full-scheme-summary.txt`, `full-scheme-console.txt`, `full-scheme.xcresult` |
| Failed method alone, no source change | 1 | 0 | 0 | 0 | `isolated-rerun-summary.txt`, `isolated-rerun-console.txt`, `isolated-rerun.xcresult` |
| Normal BuildProject, after testing | build succeeded | 0 build errors | — | — | `normal-build.txt`, `normal-rebuild.txt` |

The first build failed on a malformed build.db before compilation. Opening the project had exposed a separate headless workspace using a different build database; selecting the already-open Xcode window succeeded without deleting caches, changing RAMNest settings, changing DerivedData preferences or editing the project. The failed receipt remains evidence, not behavioral RED.

All three copied result bundles have Info.plist and were successfully read by xcresulttool. Its full-scheme top-level summary reports **752 distinct test results: 742 passed, 1 failed, 9 skipped**. The per-device summary, native-tool results and parsed full text report **913 expanded executions: 903 passed, 1 failed, 9 skipped**. There are 21 dynamically parameterized tests with 182 runs. These are different counting levels, not missing results. `parsed-full-scheme-results.json` checks the full expanded enumeration and records all classes, skipped names and the failed method. Do not sum the focused reruns into full-suite coverage.

### Failed gate

`SignedRedactionQualificationTests/testCurrentRevisionChangesWhileActualVerifiedJobIsHeldPreventHostArtifact()` threw `OperationError.workerCrashed` during the whole-scheme run (1.582 seconds), reported through its fixture cleanup at source line 1168. The method's intended behavior is to hold an actually verified worker result, advance the current revision, release the hold, then reject the stale result with revisionConflict and no host artifact/destination.

The identical method passed alone without source changes. This is an **unresolved full-suite/intermittent failure**, not a diagnosed race, proven watchdog event or fixed defect. No matching recent LDUPdf crash report was found in the inspected user DiagnosticReports file listing. Retain the original failure, console and `failed-test-activities.json`; do not substitute the isolated pass for the failed gate. Further corrective implementation requires diagnosis and its own tests-first evidence, not an assertion relaxation.

The result archive additionally contains four runtime warnings stating that a method should not be called on the main thread because it may cause UI unresponsiveness. Their call-site attribution was not established here; no responsiveness/performance PASS is inferred.

### Current E1/E2/component evidence

| Gate / selection | Full-scheme result | Disposition |
|---|---|---|
| E1 / DependencyQualificationTests | 13 passed | Current bounded native import/lifetime, denial, cancel/kill/watchdog regressions pass; original dependency qualification evidence remains separately scoped. |
| E2-edit / ContentQualificationTests | 17 passed | Bounded prototype tests pass; owner-accepted unresolved generated-stream-boundary Medium and unexecuted additional controls remain. Not fully qualified E2-edit. |
| E2-platform / PlatformQualificationTests | 67 passed, 8 skipped | Bounded stored-appearance/finite-visibility profile, owner-accepted limitations. Deferred authoring skips are not passes; structural dependency adoption/provenance qualification remains open. |
| E2-OOXML / OOXMLQualificationTests | 51 passed | Current useful-subset regression; historical independent mixed-profile consumer evidence remains in E2-OOXML.md. No arbitrary Office fidelity claim. |
| E2-OCR / OCRQualificationTests | 24 passed, 1 skipped | Active bounded recognition/lifecycle regression passes. Offline first-run/no-model-download method is owner-retired, not privacy proof. |
| T020 / RuntimeOutputVerifierTests | 68 passed | Bounded generated-raster verifier regression passes. |
| E2-redaction / leaf/source/optional/capture selections | 87 passed | Bounded producer/source-admission regression passes. |
| E2-redaction / SignedRedactionQualificationTests | 78 passed, 1 failed | Current combined signed gate fails; isolated failed-method pass is diagnostic only. Prior T021 bounded acceptance is retained as historical acceptance, not revoked or promoted into this gate. |
| T022 / local-boundary selections | 54 passed | Component policy/cleanup/profile checks pass; not full Q11/SC-007 egress acceptance. |

Source for owner exceptions: `../Handoffs/t016-t017-owner-accepted/HANDOFF.md`, propagated current spec/plan/tasks. Some older E2-edit/E2-platform pages still lead with older failed/unchecked states; their dated outcomes remain history. The propagated owner acceptance and current test receipts above describe this run. T016/T017 checkboxes remain as the owner directed; no additional acceptance is fabricated.

## Signed normal product boundary

A normal incremental build initially left the test-modified embedded worker in the app, while the standalone worker had the ordinary profile. `normal-product-profile.json` preserves that failed packaging observation: embedded worker retained broad XCTest read-only/Mach exceptions, and worker hashes differed. It must not qualify the ordinary app.

The worker and app entry source mtimes were refreshed without changing bytes (`normal-rebuild-unchanged-source.json`), then BuildProject rebuilt/re-embedded normally. No entitlement/settings edit or manual codesign operation was used to manufacture a profile. Final `normal-product-final-profile.json` verifies:

- Host entitlement dictionary exactly `{com.apple.security.get-task-allow: true}`: unsandboxed Development Debug host.
- Both workers exactly `{com.apple.security.app-sandbox: true, com.apple.security.get-task-allow: true}`; no broad file, Mach, network or cloud authority.
- Host and each worker pass codesign --verify --strict and carry Hardened Runtime.
- Standalone and embedded worker executable SHA-256 both `7e06fa9ffb2d945ae5cfaf4240c4659a07ace26d9dc6ebcc3616b42f0373c4c6`.
- Final host executable SHA-256 `da7d77f7edb104defc35acd6bee443afa0143bc94e6dbb06a7b21cb2ab8bdffb`.
- All 127 tested source hashes are unchanged.

This final signing evidence is separate from the XCTest-injected runtime artifacts. No new interactive normal-app launch or selected-file/TCC flow was performed. The analysis resource `T016CaptureSnippet.md` remains bundled and must be dispositioned before release; it is not hidden as a clean packaging result.

## T023 behavior coverage and explicit gaps

Current passing selections include OperationSchedulerTests (11), SingleWorkerLifecycleTests (9), SingleWorkerRecoveryTests (3), DocumentWorkerClientTests (18), FoundationStageTests (35), OutputSafetyTests (27), PlainSelectedURLTests (5) and ExportCoordinatorTests (2). Their exact names/counts are in `parsed-full-scheme-results.json`; the independent read-only audit is `coverage-review.md`.

They exercise one native lane, busy second clients, FIFO queued canaries, cancellation/drain/watchdog, explicit recovery without replay, actual verified PDF round-trip plus parent-only new-copy publication, source/collision/alias safety, real POSIX denial and actual cross-volume owned-fixture publication. Preserve their boundaries:

1. **Composed supported edit → selected PDF output is not demonstrated.** The actual text/image edit tests and round-trip/publication tests are separate. The existing manual Save-panel runner is explicitly a non-PDF synthetic byte-flow check, not an edited-PDF journey.
2. **Whole-operation serial publication composition is not demonstrated.** Existing scheduler/signed-worker tests use descriptor canaries; scheduler executor drain must cover validation, publication and cleanup, not merely RPC return. This does not require inventing a batch framework or implementing T082+.
3. **Ordinary user UI is downstream.** ContentView exposes only qualification status; the single passing UI test checks that honest status. T024/T029 own reader/menu Open/Save work and depend on T023. Do not implement T024+ here or label DEBUG seams a delivered ordinary user workflow. The literal T023 journey needs explicit owner disposition to avoid this phase-order conflict.
4. **TCC observation remains unrun.** Real chmod denial and injected errors do not establish OS privacy authorization/denial. No TCC reset, Full Disk Access change or permission-dialog automation was attempted. Native selected Open/Save observations require the normal signed host and actual user/environment interaction; do not revive host security scopes.
5. **Predecessor exceptions persist.** T016 Medium/additional-control linkage and qpdf reproducibility/adoption are not cured by green existing tests. See the owner-acceptance handoff; T017 eight deferred authoring tests must stay deferred.

## Remaining Q0/Q9/Q11/resource/release gates

- Q0/T090: full 100-run workflow source-safety matrix is downstream and unrun; current foundation safety tests are not SC-003 certification.
- Q9: current native lifecycle, malformed/active-content, revision, alias and unpublished-stage selections pass within their fixture domains; the full-scheme failure and actual selection/TCC/composition gaps above keep FoundationExit open.
- Q11/T091: process/interface-attributed document-egress coverage is downstream and unrun. Worker network denial/profile and T022 policy tests are partial evidence only. Offline availability is retired, never a substitute privacy pass.
- T093: minimum advertised hardware/macOS matrix, 1,000-page stress, main-actor traces and internal parser RSS guarantees are unestablished. Owned-buffer caps and watchdogs do not prove a hard third-party RSS ceiling.
- T095/T097/T098: final independent release review, archive, Developer ID/notarization/install and whole-release acceptance remain unrun.

## Stop and successor handoff

T023 is **not checked**. No story work starts. Next work should diagnose the preserved full-scheme failure, then agree whether T023 qualifies the existing foundation through a bounded composed qualification seam while ordinary end-user UI remains assigned to T024/T029 (or refine/resequence the approved requirements explicitly). Real selected-file/TCC observations and the predecessor exception dispositions must remain separate, truthful gates. See `../Recovery.md` for existing failure semantics and operator guidance, not a new recovery subsystem.
