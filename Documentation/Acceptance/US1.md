# US1 / T030 — reader acceptance

**Status: ACCEPTED — T030 completed by explicit owner acceptance on 2026-11-14 for the tested personal-use reader scope.**

Owner requested checking T030 after the useful native Open/Edit/Save As/reopen UI PASS, the 100/100 current-Mac native-paint benchmark with unchanged sources, focused regression passes and bounded independent reviews. Accessibility acceptance is owner-waived. This closure does not claim universal visual correctness, all minimum hardware/OS configurations, distribution/notarization, a complete shared-scheme run or completion of the entire editor. Those recorded broader limitations remain outside this bounded milestone and with later qualification/release tasks. Historical failures/cancellation and runtime warnings are unchanged. No new test, build, source edit or follow-on implementation is required by this administrative closure.

**Owner update (2026-11-14):** LDUPdf is for personal use. Accessibility/VoiceOver/exhaustive keyboard-only acceptance is explicitly waived and cannot block T030 or delivery. FR-045 is best-effort and SC-006 is retired as a gate under the accepted constitutional exception. Keep existing controls/shortcuts/labels; no further accessibility audit or testing is required. Historical failed/unrun accessibility evidence remains unchanged, not relabeled PASS. This supersedes earlier accessibility-blocker wording below; other non-accessibility requirements and the useful primary-UI PASS remain intact.

## Latest owner-requested useful UI result

**PASS:** the single selected native Open → bookmark add/rename/remove/navigation → Save As new copy → close/reopen workflow passed, with persisted bookmark/readback and original/collision canary checks. Exactly **1 passed / 0 failed / 0 skipped**; no full UI suite rerun. Receipt: `Documentation/Evidence/T030/primary-open-edit-save-reopen-ui.xcresult`; explanation: `primary-useful-ui-pass.md`. Normal native Debug host/worker signing boundary was restored and verified afterward (`after-primary-ui-normal-debug-profile.json`).

Per the owner's current direction, peripheral scenarios, further benchmark/oracle reruns and speculative test expansions are stopped. The earlier moved-source focused rerun was canceled and archived honestly (`moved-ui-rerun-interrupted.xcresult`); it is not a pass. No further test run is in flight. Accessibility/VoiceOver/keyboard-only checks are now explicitly owner-waived and non-gating; other unexecuted non-accessibility specification gates remain unproven.

## Approved scope

Standard selected Open/Edit + Save As a distinct new copy. Preserve originals, existing destinations, exact selected-access policy, private staging and honest failure reporting. In-place replacement and custom crash recovery remain deferred. Main app is unsandboxed; the signed PDF worker remains independently sandboxed. No new file-authority framework or scope change is needed for this qualification.

## Current observed gates

| Gate | Result | Evidence / boundary |
|---|---|---|
| Spec prerequisites and checklist | PASS | Feature `specs/001-macos-pdf-editor`; requirements 16 checked / 0 unchecked; markers untouched |
| Native shared-scheme build-for-testing | PASS | BuildProject on LDUPdf / My Mac; 03:46:28 after retention correction |
| Original benchmark baseline | FAIL | `Documentation/Evidence/T030/resume-benchmark-red.xcresult`: 1 failed selector; 32 actual paints, resourceLimit from input 33 |
| Retention correction focused tests | PASS, bounded | `retention-focused-green.xcresult`: 8 passed / 0 failed / 0 skipped / 0 not run; lifecycle, consumption, recovery latch, dedupe and publication compatibility |
| Independent exact-delta retention review | ACCEPT, bounded | No High/Medium regression; parent verified both production hashes; `Documentation/Evidence/T030/retention-independent-review.md` |
| Latest 100-file timing run | PASS, bounded endpoint | `benchmark100-green.xcresult`: 100 attempted, 100 actual attached native paints within 3 seconds, zero fixture errors; prior 95/100 failed receipt retained |
| Approved profile + impacted compatibility selection | PASS, bounded | `profiles-and-impacted-regression-green.xcresult`: 14 passed / 0 failed / 0 skipped / 0 not run, including Fit, literal border, unsigned slot, original XYZ, closed wire and permission checks |
| Corrected AP/visibility focused selection | PASS, bounded | `appearance-visibility-focused-green.xcresult`: 5 passed / 0 failed / 0 skipped / 0 not run; standard F=1 saved ink preserved, missing AP refuses, Hidden/NoView remain unpainted |
| Source preservation during fresh benchmark | PASS, bounded | All 100 before/after SHA256 values equal manifest; per-input attachments retained |
| Focused native UI repeat | FAIL | Only two affected recovery/reselection selectors rerun: both failed native GoToWindow dismissal wait; `focused-ui-pair-and-visual-fail.xcresult`. Historical complete selection remains 5 passed / 2 failed |
| Focused native visual regression | PASS | Same finalized selection: shell light/dark and native page-pixel appearance selectors both passed; no baseline changed |
| Focused keyboard corrections | PASS, bounded | Actual native events: initial 1 passed / 4 failed → 5 passed / 0 failed / 0 skipped / 0 not run; `keyboard-initial-red.xcresult`, `keyboard-focused-green.xcresult` |
| Complete keyboard-only accessibility acceptance | OWNER-WAIVED, non-gating | Focused controls passed historically; no exhaustive accessibility-only workflow run is required |
| Actual VoiceOver | OWNER-WAIVED, unrun/non-gating | No PASS claimed; owner accepts absent/failing accessibility qualification for personal use |
| Independent readable-pixel validation for timing corpus | NOT QUALIFIED | Native paint identity/storage is measured; existing bounded rendering qualification is not full-corpus visual correctness |
| Normal runtime launch/debug | PASS, diagnostic only | RunProject attached and `process status` verified running; stopped afterward. No UI acceptance inferred |
| Desktop control availability | BLOCKED on current path | computer_use capture failed at cua-driver session setup; native test/debug tools remain usable |
| Normal signed Debug product profile after primary UI | PASS, Debug only | Strict signatures, unsandboxed host, sandboxed standalone/embedded workers without test temporary exceptions, matching worker executable hashes; not distribution/notarization |

## Measured environment and limits

Observed benchmark: Mac16,9 Mac Studio, Apple M4 Max, arm64, 14 processors, 38,654,705,664 bytes physical memory, macOS 27.2.1 build 26B131, 1x backing scale, DEBUG XCTest host. Host/worker signatures and Hardened Runtime were checked by the harness; this is development qualification, not Developer ID distribution/notarization.

Clock runs from immediately before the signed reader service Open to the real attached PDFSnapshotView native paint callback in an 800×600-point window. Source pre-hashing warms filesystem cache; no cache purge, controlled cold-worker start or panel/complete-shell latency claim. Latest 100/100 painted run maximum: 0.237973167 seconds; median: 0.08281902099999999 seconds, programmatically aggregated from all 100 per-fixture receipts (`benchmark100-green-aggregate.json`). Prior 95/100 receipt retains its own maximum/median and five failures. This Mac is not proof of every minimum advertised hardware/OS configuration.

The historical five failed inputs were rep-065/068 unsupported rendering, rep-072 Open verificationFailed, rep-073/074 unsupported Open. They now paint successfully in the unchanged-corpus 100/100 run after approved profile implementation. Earlier failures remain retained; the prior 95/100 numerator did not accept them or Q1 as a whole. No corpus replacement, deadline increase, comparator relaxation or permission bypass is authorized. Owner subsequently approved bounded simple Link-border-without-AP display and explicit local /Fit bookmark support; refinement was immediately propagated to plan/tasks/research/data-model/contract/quickstart. IDs/statuses for all 100 tasks and the acyclic dependency graph were preserved, with 51 valid requirement ownership rows and eight stories. Existing unrelated manifest-ref versus Markdown trace differences are recorded, not reported clean or silently repaired (`profile-propagation-validation.json`).

The pinned independent QA toolchain was verified, and Poppler captured 100 original-source first-page references with source hashes unchanged (`independent-source-first-pages/receipt.json`). These are source references, not app-render comparison or acceptance. Parent visually inspected note and stamp/link references; the visible border must not be omitted to pass the failing input.

The focused UI/visual selection started at 04:06:36. The tool request timed out while Xcode continued execution; parent did not launch a competing run, then retained the finalized readable bundle. Exact result: 2 visual passes / 2 UI failures / 0 skipped, four accounted selectors. Native per-character path entry and GoToWindow dismissal timeouts remain real failed evidence, not product-render failures or passes. Native runtime/QoS/main-thread warnings are retained and not silently cleared.

Nine newly authored profile selectors compiled and executed on current pre-extension production: 1 passed / 8 failed / 0 skipped / 0 not run (`profiles-initial-red.xcresult`). Fit downstream navigation/conservation/save/loss assertions behind import remain authored but unexecuted, not individually demonstrated RED. A single source writer now implements only the approved profiles/corrections; parent owns focused native GREEN and independent review. Per owner instruction, no full UI suite is repeated for each change; only affected selectors run, with broader regression at justified integration checkpoints.

The original profile 9/9 GREEN was rejected as qualification after independent review found four Medium oracle problems. Parent confirmed ISO 32000 default border and Invisible semantics, independently calibrated centered stroke width with pinned Poppler source renders, corrected literal ink/clear samples and paired zero-width/visibility expectations, and isolated Popup AP canaries with an explicit unrelated zero-width Link. Corrected test exposed real inset/default/F=1 bugs. A new standard-Square F=1 test also reproduced silent ink loss, then passed after the subtype-aware fix. Missing saved AP still refuses rather than regenerating a Square appearance.

Fit loss controls now mutate actual final candidate bytes through the existing fixed DEBUG native helper, prove exact serialization/unrelated graph preservation, independently read the changed target with CoreGraphics, and distinguish failed mutation/witness (verificationFailed) from production verifier fidelity refusal. The corrected loss selector passed alongside a real Fit positive. Native receipts: `border-loss-green-square-red.xcresult`, `appearance-visibility-focused-green.xcresult`, and `profiles-and-impacted-regression-green.xcresult`. Final eight production hashes are frozen in `profile-final-source-hashes.json`; independent final review accepted the bounded delta without substantiated High/Medium findings, and parent reverified all eight hashes (`profile-final-independent-review.md`). These scoped passes do not settle full keyboard/VoiceOver, minimum-platform or all-corpus readable-pixel qualification.

The affected moved-source/reselection run started at 04:45:43 was stopped after foreground interference and preserved as canceled, not accepted. After the owner's explicit direction and confirmation of an uninterrupted desktop, only the main workflow ran; it finalized PASS. No complete UI suite was rerun, and no additional test is running.

## Historical follow-ups and retained limitations — not reopened T030 work

- Retention, keyboard and profile reviews were reconciled; focused/native UI results and final source hashes are archived above.
- The five former source-profile refusals were corrected and all 100 inputs painted in the final benchmark; initial failed receipts remain retained.
- Full-corpus independent visual correctness, broader hardware/OS qualification and any future installed-artifact/TCC qualification are not implied by the current reader acceptance.
- Exhaustive accessibility/VoiceOver acceptance is explicitly owner-waived; do not schedule it as a delivery blocker.
- Finalized readable result archives and the normal Debug product signature/worker boundary were preserved and verified. No new test run is started by this closure.

No commit, push, release, full-suite or MVP acceptance is claimed. Before/after_implement hooks are absent from the existing extension registry. Detailed evolving receipts: `Documentation/Evidence/T030/resume-scope-and-ui-review.md` and `acceptance-review-findings.md`.
