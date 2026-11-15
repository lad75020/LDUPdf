# T024 — Reader tests-first contract and native UI scenarios

**T024 COMPLETE — compiled, executed and independently reviewed intentionally RED tests-first deliverable.** M1 is resolved; exact-source re-review accepts this test task with no remaining substantiated High/Medium. T024 is checked, but Reader/US1 is not implemented or accepted. Scope ends before T025–T030.

## Scope sanity and setup

Active pointer `.specify/feature.json` selects `specs/001-macos-pdf-editor`. T023's owner-approved bounded foundation exit is accepted; its ordinary UI/panel/TCC exclusions remain active, not silently counted as delivered. T016/T017 accepted exceptions remain unchanged.

T024 is a test task: ordinary explicitly selected Open, immutable reading/display and explicit PDF outline edits persisted only through Save As a distinct new copy. Preserve originals and existing destinations. No host scope/bookmark broker, directory scan, persisted authority manager, backup/journal, new engine/XPC endpoint, automatic replay or custom crash recovery was added. No UI implementation, real search/bookmark service, performance claim or screenshot-baseline infrastructure is in scope.

Prerequisites script resolved the absolute feature path and available artifacts. Requirements checklist is read-only and passed 16/16, 0 unchecked. Existing Swift/Xcode/universal ignore rules were verified sufficient; no Docker/Node/ESLint/Prettier/Terraform/Helm setup was detected. No before_implement/after_implement hooks are registered. Baseline is master at `00009996f5c72bad6d7ff705cc08a69d11fee771`, substantially dirty before this task; no reset, branch switch, commit or push. `Documentation/Evidence/T024/baseline.json` freezes 129 native source hashes, all task states, dirty status and T023 receipt references before the isolated source writer.

## Files and minimal compile surface

Canonical prefix: `Native/LDUPdf/`.

- `LDUPdfTests/Contract/ReaderTests.swift`: nine XCTest contract/diagnostic methods and a test-local `ReaderContractPort`/explicitly unavailable binding. Query/bookmark positive contracts fail at the declared missing service, not a missing type or unconditional XCTFail. Existing FileGrantStore/SessionStore import, permission policy and independent fixture admission precede the missing port where applicable.
- `LDUPdfUITests/ReaderWorkflowTests.swift`: six native XCUITest scenario bodies. They launch the real app, explicitly activate it, send real Cmd-O and require a native panel. No debug URL injection, fake reader UI, coordinates or skipped/expected-failure wrapper substitutes for the workflow.
- `LDUPdf/Domain/OperationValues.swift`: one closed reader command case, its payload admission arm, and value-only reader commands/view/anchor/result compile declarations. The typed declarations reuse this already shared app/worker file, avoiding a new target-membership/project edit. No production service implementation or advertised capability exists.
- `LDUPdf/Domain/OperationRequestDecoding.swift`: explicitly admits only the reader tag and its single typed command field; legacy command bodies are preserved.

The identical synthetic fixture body is compiled in each owning test file/module rather than adding project-level shared membership. It is not an app/worker implementation. Core Graphics/Core Text generate selected synthetic PDFs off MainActor, independent PDFKit readback checks page count/text/geometry, a locked fixture uses random in-memory-only credentials, POSIX denial is proven with actual chmod/open, and owned readback/cleanup runs on failure. No private user PDFs or passwords in source/arguments/logs are used.

The source proposal's separate ReaderContractValues/helper files were mechanically integrated into existing shared membership and the two requested test files. A missing `try` was corrected before the first native build; source-visibility/compile problems were not counted as RED. No Xcode metadata, build settings, signing configuration, dependency or existing test-body edit was made.

## Native execution

Project `Native/LDUPdf/LDUPdf.xcodeproj`, existing workspace window `windowtab-8uNAYJz9mD`, shared scheme/test plan LDUPdf, destination My Mac; Swift 6.4 strict-concurrency build. Native builds/tests were serialized.

All evidence names below are relative to `Documentation/Evidence/T024/`.

| Gate | Passed | Failed | Skipped | Not run | Disposition / archive |
|---|---:|---:|---:|---:|---|
| BuildProject build-for-testing | build succeeded | 0 build errors | — | — | `initial-build-for-testing.txt`, `final-build-for-testing.txt`, `review-fix-build-for-testing.txt` |
| ReaderTests after review correction | 3 | 6 | 0 | 0 | Intended contract RED plus explicit unavailable-dependency diagnostic, `contracts-reviewed-red.xcresult` |
| ReaderWorkflowTests + old bootstrap companion, final | 1 | 6 | 0 | 0 | All six reader cases reach intended missing-panel RED; old bootstrap passes, `ui-red.xcresult` |
| Pre-existing affected unit/integration regression, 11 classes | 404 | 0 | 0 | 0 | Separate expanded-execution GREEN after correction, `protected-reviewed-regression.xcresult`; 243 aggregated tests |
| Normal app/worker rebuild | build succeeded | 0 build errors | — | — | `reviewed-normal-final-build-r2.txt`, `reviewed-normal-final-r2.json` |

### What RED actually proves

Six contract tests fail at providerUnavailable or precise expected-error comparisons against it. The binding is **test-local and explicitly unimplemented**, not an actual signed-worker ReaderQueryService or delivered app API. Native XCTest executes the declarations on valid independently checked fixtures; it does not prove worker search, production import, bookmark mutation or file publication. Wire/admission, existing permission policy and the separately arranged unavailable-dependency diagnostic account for the three naturally passing cases. Initial `contracts-red.xcresult` remains 2 PASS/6 RED; it is not overwritten by the corrected 3 PASS/6 RED run.

The final six UI failures are all `Missing native NSOpenPanel/NSSavePanel after document command`, after real app launch/foreground admission and Cmd-O. Later search, page/display/appearance, outline-edit, native Save As/reopen, locked/denied/invalid/moved recovery assertions are authored scenario bodies but have not executed past that first missing Open gate. The fixture admission, owned source readback and cleanup did execute. No real Open/Save panel success, TCC decision, VoiceOver/human outcome, SC-001 timing or reader/US1 GREEN is claimed.

The earlier bootstrap-only attempt timed out at the tool boundary and ultimately failed native launch (`Application ... does not have a process ID`). Its finalized `bootstrap-ui-baseline.xcresult` and launch sample are retained; they are not feature RED. Normal RunProject without debugger then visibly launched the unchanged qualification app. A later initial combined UI run had one foreground-precondition failure; `ui-initial.xcresult` remains preserved. Adding explicit actual app activation—not a fake launch result—produced the final six missing-panel failures and passing bootstrap. The transient startup cause was not conclusively diagnosed; a sample showing framework load/debug-image notification is not a root-cause verdict.

Every copied xcresult has Info.plist and was read with xcresulttool. Full summaries/consoles are retained separately from the tool's truncated inline lists. Parsed summaries enumerate the actual totals and per-class states; GREEN regressions are never used to qualify an unexecuted reader test.

### Authored assertions and follow-on owners

- **Open/isolation (FR-001):** selected three-/two-page documents, distinct session/revision/PageIDs, immutable stored snapshots; errors for actual locked, zero-byte/invalid, POSIX-denied and moved synthetic inputs; explicit reselection, no scan. Foundation fixture imports are not production metadata/permission inspection.
- **Queries/navigation (FR-002/003):** known literal phrase on pages one/three, finite positive PDF-space result quads bound to exact session/revision/PageID, result stepping/boundary and foreign-result-set refusal, stable page anchors and bounds, stale/cancelled/unavailable outcomes without commits.
- **Outlines (FR-004):** explicit add/rename/remove/navigate, stable IDs/page anchors, revision/dirty changes only on mutation, stale mutation refusal, distinct-copy persistence and independent outline/page readback after reopen, preserved source/existing outputs.
- **Presentation (FR-002/005):** zoom/fit/display/system-light-dark values remain presentation-only; no changed source, revision or dirty state. No pixel- or performance-certification claim.
- Closed canonical OperationRequest reader payloads round-trip; unknown nested keys/tags, multiple tags, null/missing fields, malformed values and invalid bounds refuse. This does not implement any reader capability.

T025 must replace the test binding with production session/view composition using **the same SessionStore being asserted**. The current fixture store and unavailable port are not runtime integration; do not wire a separate store and falsely count immutable assertions. T026 binds query/search/navigation/stepping to the actual signed worker and exact source/revision membership. T027 binds explicit outline stages, canonical permission preflight, stable anchors, immutable revision commit and existing new-copy publisher. T028 owns immutable native display; T029 owns real menus/panels/recent/reselect/focus. Align future UI selectors to observed native accessibility roles/labels, not mock controls. The current panel helpers assume English labels and sheet/dialog roles; downstream successful panel execution must validate them. T030 remains the real US1/performance/accessibility exit.

## Independent review correction

Initial exact-source review (`initial-review-hold.md`, delegation `deleg_f9ca0a88`) found one Medium: an ordinary valid-query test expected providerUnavailable without arranging an unavailable provider, which would reject a working normal binding. T024 stayed unchecked. The normal test is now `testStaleAndCancelledQueriesDoNotCommit` with its stale/cancel assertions intact; it no longer requires an available query to fail. Separate `testExplicitUnavailableReaderDependencyDoesNotCommit` explicitly constructs a distinct unavailable dependency and requires its exact refusal/no commit. No service implementation or weakened positive/stale/cancel assertion was used. Build-for-testing passed, all nine contracts executed 3 PASS/6 intended RED, and the protected 404 expanded executions passed again. Exact-source re-review (`final-review-accept.md`, delegation `deleg_a61a0403`) accepts the test-task correction with no remaining substantiated High/Medium; parent verified all four reviewed source hashes against the final source and execution record. The original HOLD and failed receipts are retained. Re-review did not independently execute native tests; parent executed the corrected class and repeated the 404-case regression selection.

## Final normal products and acceptance boundary

XCTest-injected embedded-worker privileges were observed separately in `normal-incremental-profile.json`; they were not treated as ordinary-product authority. A normal app/worker rebuild/re-embed with source bytes unchanged restored the closed profiles, Hardened Runtime and strict signatures. Host remains unsandboxed with get-task-allow only; worker has app-sandbox and get-task-allow only. Standalone/embedded worker bytes match. The first post-review normal rebuild still left the embedded test-injected worker; its failed profile check is retained in `reviewed-normal-final.json`. A second ordinary host-only rebuild re-embedded the already normal standalone worker. No manual resigning or project/signing-setting changes were made. Exact copied products in `reviewed-normal-final-r2-products/` were strictly verified; `reviewed-source-hashes.json` freezes the final candidate. Earlier `normal-final-products/` and `final-source-hashes.json` remain the pre-review snapshots, not current-source evidence. Final discovery enumerates 781 enabled methods, including nine reader contracts/diagnostics and six native reader workflows; the replaced stale/cancel method is absent, not silently duplicated.

This is a compiling, executed RED test deliverable, not a GREEN reader or full-scheme/feature/release pass.
The seven UI main-thread runtime warnings remain retained and unattributed; no responsiveness claim is made. The bundled administrative `validate-tasks.py` crashes at line 106 on its pre-existing int-versus-string story comparison; SHA-256 matches the frozen pre-task mirror, and that tool is not reported as passing or changed outside this task. `bundled-task-validator.txt` retains its failure. An independent executed structural check verifies all 100 task IDs/descriptions/dependencies/parallel/story mappings against the manifest, preserves the acyclic graph, 51 FR/SC traces and eight story mappings, and confirms only T024's checkbox changed. This alternative is administrative evidence, not a fabricated bundled-validator PASS. Keep T025–T030 unchecked and unstarted here. T024 test-task gates and exact-source reviews are reconciled; all failed receipts remain intact and no failed reader assertion was changed into a product PASS. Final evidence and task/traceability validation are recorded in `Documentation/Evidence/T024/status.json` and `final-validation.json`.
