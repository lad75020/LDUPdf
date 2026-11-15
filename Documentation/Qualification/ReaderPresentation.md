# T028 — native reader presentation qualification

## Disposition

Implementation and native evidence are complete for the bounded ordinary-document presentation component. **T028 is checked complete for that presentation scope after exact-source reconciliation of the focused optional-content fix review.** This is not T029 native document-command acceptance, T030/US1 acceptance, full-suite GREEN, encrypted full-reader support, or distribution acceptance.

## Approved boundary

The original PDFView drawing override crashed when PDFKit invoked it on a background tile queue. Its failed receipts remain under `Documentation/Evidence/T028-T030/`. The task-authorized fallback now performs PDF parsing, source I/O, hashing and raster preparation off the main actor, using the existing single signed worker, serialized native lane and lifecycle/watchdog. Main-actor AppKit presentation consumes immutable raw raster/value metadata, not PDFDocument/PDFPage objects or encoded PDF/image decoding.

The owner explicitly approved bounded reuse of the existing in-worker saved-appearance/qpdf adapter for **private display raster preparation only**. Refinement was immediately propagated into the specification, plan, tasks, research, data model, operation contract, quickstart and task manifest. Evidence: `T028-display-adapter-refinement-before.json` and `T028-display-adapter-propagation-validation.json`. All 100 task identities/states/dependencies, 51 FR/SC trace rows and eight story mappings were preserved.

No source replacement, source autosave, new process, library/lifecycle owner, access broker, persisted grant, scan, backup, journal, recovery framework or publication authority was added. Prepared overlay PDFs are ephemeral private rendering inputs, never canonical revisions or publishable edit results. Current authoring/publication remains the existing explicit Save As new-copy pipeline.

## Implementation and measured gates

- Closed `readerRender` request/reply admission reuses the existing transport, exact source/revision bindings and private descriptor stage. Raw RGBA does not enter the bounded JSON envelope. Completed outputless render values are consumed without exhausting retained scheduler results.
- Each view serializes requests, rejects stale session/revision/viewport/state/backing-scale replies, caches at most 16,000,000 raw raster bytes and permits one at-most-8,000,000-byte in-flight result. These are raw raster bounds, not total process RSS guarantees.
- Every actually visible page is included in allocation; native tests cover eight low-zoom pages and large two-page viewports. First-readable/completion observations require actual native paint coverage, not assignment or optimistic manifest coverage.
- Page/zoom/fit/layout/theme controls do not modify canonical PDF state. Per-window display settings remain isolated over the same canonical service/store. Search-result quad mapping is verified against actual signed raster pixels at display aspect across crop offsets and all quarter turns.
- Core Graphics paints the original content. A separate production display-only adapter copies exact saved normal annotation/widget AP streams/resources into a transparent overlay, preserving source page geometry and explicit appearance-state selection. It does not regenerate appearances from widget V/DA or annotation C.
- Unsupported/protected AP preparation refuses before raster output. Authored copy denial retains precedence for text requests; the existing authenticated encrypted query path is unchanged. UI text selection/copy is explicitly unavailable in this presentation component.

## Current receipts

All paths below are relative to `Documentation/Evidence/T028-T030/`.

| Gate | Actual result | Evidence |
|---|---|---|
| Current presentation selection | 35 passed, zero failed/skipped/not-run | `t028-current-final-35-green.xcresult` |
| Signed renderer/profile/adversary controls | 16 passed within the 35 selection | Same bundle |
| Native canvas/quad/stale/draw/viewport controls | 12 passed within the 35 selection | Same bundle |
| Reader-state/service controls | Six passed within the 35 selection | Same bundle |
| Native six-state visual comparison | One selector passed within the 35 selection | Same bundle; `visual-reference-r5/`, `visual-parent-approval-r5.json` |
| Earlier repeated visual comparison | Passed in a separate execution | `t028-visual-repeat-green.xcresult` |
| Existing reader components | 80 passed, zero failures/skips before the final conservative OC guards | `t028-reader-regression-80-green.xcresult` |
| Foundation/lifecycle selection | 427 passed before the display-adapter append; not represented as a final full-suite run | `protected-after-reader-render-427-green.xcresult` |
| Production overlay draw bypass control | Genuine RED with 20 issues; exact call site restored before GREEN | `t028-saved-ap-real-callsite-bypass-red.xcresult` |
| Optional-content finding reproduction | Two selectors failed on the real pre-fix worker | `t028-optional-content-before-fix-red.xcresult` |
| Initial OC fix | Two selectors still failed on null-valued/early-filter cases | `t028-optional-content-first-fix-still-red.xcresult` |
| Corrected OC fix | Both selectors passed with empty stage, balanced cleanup and source/canonical preservation | `t028-optional-content-green.xcresult` |
| Current-source Release configuration | Build succeeded, production method linked outside DEBUG | `production-display-release-oc-build.xcresult`, build log, `current-release-oc-normal-profile.json` |

The final 35 selection contains 16 signed tile tests, 12 canvas tests, six ReaderView tests and one visual selector. Earlier 22/26/28/31/32 counts and failures are retained as historical receipts, not substituted for the current result.

## Independent review and corrections

`core-independent-review.md` accepted bounded wire/resource/policy/descriptor/scheduler/stale-value logic with no High/Medium findings. Thirteen non-excluded current source hashes were verified; rendering/viewport corrections were explicitly excluded from that first review.

`final-display-review-request-fix.md` accepted the viewport fences, historical prefix preservation and source-based oracle correction, but found one High: annotation/AP optional-content visibility could be discarded while generating an overlay. The fix refuses source catalog OCProperties during overlay preparation, annotation OC before visibility filtering, and OC/OCG/OCMD dependencies throughout AP/resource closure. Qpdf `getDictAsMap` preserves null-valued keys that `hasKey` omits; the Swift preflight also refuses annotation OC before hidden/no-AP early exit. No layer rendering or visibility normalization was introduced. `optional-content-fix-independent-rereview.md` confirms the single High is addressed, with no new High/Medium finding in the exact delta. All three inspected source hashes match the final tested files.

The original saved-AP test's 90/270-degree literal masks incorrectly assumed a different Y stretch. Native inspection of the **original source CG page**, independently of the producer/overlay, and saved raw RGBA attachments established the correct source-defined positions. Fixed literal colors/interior masks remain exact; source fixtures, contradictory widget values, white OFF pair, hidden-yellow canary and full original-CG oracle were not weakened. The reviewer independently checked the attachments and accepted the correction. The real production overlay-draw bypass still fails the corrected test. Diagnostic evidence is in `production-saved-ap-pixel-diagnostic/` and retained console/bypass receipts.

## Visual environment and limits

The snapshot harness pins the actual macOS 27.2.1 build 26B131, `.AppleSystemUIFont`, 1.0 backing scale, reduce-motion state, locale/direction/type size and native legacy/non-auto-hide scroller environment. It waits for exact current raster requests and stable native geometry. Captured alpha is composited over the actual appearance-resolved window backing; document pixels are not synthesized. Record mode intentionally fails, and approved captures reside separately from candidates. Earlier unpinned/intermittent first-window comparisons remain failed evidence. Product scroller preferences are unchanged.

Normal current Release products strictly verify, have Hardened Runtime, an unsandboxed host and sandboxed worker, with matching embedded/standalone worker executable bytes. They are **development-signed Release-configuration products** with get-task-allow; this does not establish production signing, notarization or Release pixel runtime acceptance.

Actual application Open/Recent/Save-new-copy/Close/Undo menus and sidebar/focus workflows belong to T029. Real signed end-user UI, the 100-file hardware Open-to-first-readable benchmark, keyboard/VoiceOver and Q1/story acceptance belong to T030. The earlier 100-fixture PDF primitive probe is an architecture spike, not that benchmark. No commit or push was authorized or performed.
