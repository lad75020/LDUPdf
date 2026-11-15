**Status: E2-edit = FAIL (native parent execution, 2026-11-12). 3 of 6 methods pass; 3 fail; none skipped/not run.** T016 stays unchecked. The subset fixture oracle is corrected; positive edits still fail on an added ExtGState resource category. The paired-loss pass is masked by that same earlier refusal and does not yet isolate the deliberate loss. See the latest resume below; older results and source-only wording are historical.

# E2-edit — T016 source candidate

**Disposition: NOT RUN — parent native execution pending.** No E2 PASS/FAIL is claimed. T016 remains unchecked. This lane authored source only on 2026-11-11; nothing was compiled or executed. The parent must retain actual native RED, GREEN or FAIL evidence against the signed worker before recording an exit.

Scope sanity: this gate adds only bounded DEBUG edit probes and synthetic qualification tests; Open/Edit + Save As a new copy, selected-only unsandboxed host, sandboxed descriptor-only worker, one operation, private stages and app-only no-overwrite publication remain the approved boundary; no broker, monitor, backup, journal or crash-recovery machinery is added.

The active feature is `specs/001-macos-pdf-editor`, resolved by reading canonical `.specify/feature.json`; the isolated mirror omits `.specify`. `spec.md` US2/FR-008/009/010/043, `plan.md` E2/fidelity/adapter ownership, `data-model.md` SelectionToken and `contracts/document-operations.md` govern the gate. T003/T004/T015 are marked accepted in the supplied tasks/handoff; their dated receipts are predecessor evidence, not execution of T016. No specifications, task markers, project metadata or existing native files were edited.

## Deciding native methods

All methods belong to `ContentQualificationTests` in `Native/LDUPdf/LDUPdfTests/Integration/ContentQualificationTests.swift`.

| Criterion | Exact test method | Result |
| --- | --- | --- |
| Remove the original page text object; rebuild visible replacement glyphs; extraction contains NEW_T016 and excludes OLD_T016; KEEP_P1/P2 survive | `testTextReplacementRemovesOriginalAndFullSaveMatchesIndependentLayout` | **FAIL** (native, 2026-11-11) |
| Rebuilt text keeps intended baseline, bounds and surrounding layout; independent CoreGraphics whole-page pixels equal separately authored NEW_T016 PDF, PDFKit selection bounds within 0.1pt | `testTextReplacementRemovesOriginalAndFullSaveMatchesIndependentLayout` | **FAIL** (native, 2026-11-11) |
| Actual single-glyph Type3 subset contains A only; requested AZ cannot encode/draw Z; return fidelityRequiresReview, no stage, no silent font substitution/.notdef | `testSubsetMissingGlyphRequiresSubstitutionReviewAndNoStage` | **FAIL** (native, 2026-11-11) |
| One image XObject referenced twice on selected page and once on a second page; replace only first occurrence with fresh pixels/object; same-page second occurrence stays red | `testReplacingOneSharedImageOccurrenceKeepsOtherOccurrencesByteIdentical` | **FAIL** (native, 2026-11-11) |
| Untouched second page extraction/geometry/render and every independently decoded image byte remain exact after full save | `testReplacingOneSharedImageOccurrenceKeepsOtherOccurrencesByteIdentical` | **FAIL** (native, 2026-11-11) |
| Removed native text object invalidates its revision-local locator; close cached FPDF_TEXTPAGE before removal, recreate afterward; stale admission returns revisionConflict before dereferencing old object | `testRemovedObjectInvalidatesNativeSelectionAndTextHandleCacheBeforeReuse` | **PASS** (native, 2026-11-11) |
| Real saved edit is bound to new revision/fingerprint; existing domain token validator accepts fresh and refuses old revision, wrong session/page and old fingerprint | `testSavedEditRejectsOldRevisionPageSessionAndFingerprintSelectionTokens` | **FAIL** (native, 2026-11-11) |
| Existing independent `LDUPdfNativeStage.preservation` inventory requires exact catalog/info/annotations, complete unselected-page resources and every existing selected-page named resource | `testTextReplacementRemovesOriginalAndFullSaveMatchesIndependentLayout`, `testReplacingOneSharedImageOccurrenceKeepsOtherOccurrencesByteIdentical` | **FAIL** (native, 2026-11-11) |
| Paired loss: actual text edit followed by deliberate change to an untouched page-2 image must fail fidelityRequiresReview with no stage | `testPairedUntouchedResourceLossIsRefusedAfterRealEditAndFullSave` | **PASS** (native, 2026-11-11) |
| Signed DocumentWorkerClient path admits read-only source/empty private stage, hashes actual host-readback bytes, acknowledges cleanup/drain, source bytes stay exact | All six methods above | NOT DECIDED (native, 2026-11-11): no single deciding method named in this row; see "Native results" |
| GenerateContent before closing the edited page, then FPDF_SaveAsCopy(FPDF_NO_INCREMENTAL); independent readback/extraction/render of exact saved bytes | Positive text/image methods above | NOT DECIDED (native, 2026-11-11): no single deciding method named in this row; see "Native results" |

## Source and oracle design

The in-test PDF writer authors two 240pt pages with deterministic xrefs and declared stream lengths. Page 1 has OLD_T016 at (32,160), KEEP_P1 above it, and two placements of the same 2×2 red image. Page 2 has KEEP_P2 and another use of that image. Helvetica, Courier, an intentionally unused Times-Roman resource and document information are preservation canaries. Source and expected replacement/blue-image PDFs are authored independently of PDFium. No binary/user fixture, downloaded font or new dependency is required.

The subset fixture is a real Type3 font resource named ABCDEF+T016Subset: FirstChar/LastChar 65, Differences [65 /A], a single A CharProc and a ToUnicode mapping for A. Z has no encoding, width or CharProc. Worker preflight checks those facts through CoreGraphics before issuing the explicit substitution-review refusal. This is bounded missing-glyph review qualification, not embedded TrueType/CFF subset editing or an accepted substitution UI.

The new ObjC++ helper borrows the document inside `RunStage`'s existing process-wide mutex/library/facts/permission scope. It owns/closes all pages, bitmaps, text handles and detached objects; `FPDFPage_InsertObject` consumes its argument even on failure in the pinned headers. Text removal closes the cache before `FPDFPage_RemoveObject`, advances a locator generation, destroys the detached object and refreshes extraction. The fresh image object gets its own blue bitmap and copied occurrence matrix; the shared original is never modified in the positive image case. GenerateContent occurs before page close; `RunStage` saves the document using its existing bounded full-save writer.

`ContentEditProbeStage` runs only through a fixed DEBUG mode on the existing signed foundation selector. It uses existing inspection/permission admission, safe points, read-only source descriptors, private-stage write/rollback and the 12-second worker watchdog. It refuses encrypted/signed/non-two-page/non-first-page inputs for this bounded prototype. Ordinary foundation roundTrip, command schemas, PDFEngine comparators and final-destination publication are unchanged. It returns the input inspection as input provenance, not a new revision commit or a production edit delta.

The unchanged CoreGraphics preservation inventory supplies exact decoded graph values. The probe has an explicit edit delta: on selected page 1, new Font/XObject entries may be added while every original named resource/value must remain exact; all other root entries and all page-2 resources must be equal. No key, stream byte, numeric value, font container, resource name or ordering is normalized. A harmless writer rename/repack still fails this conservative gate. Preserve divergent before/after PDFs and investigate; do not relax the comparator without the T015 paired-evidence/owner-consent standard.

Host tests use PDFKit extraction/selection geometry, CoreGraphics rendering and stream decoding on the bytes read from the actual worker stage, with SHA-256/byte count checked against the receipt. They compare separately authored expected pages and untouched original pages. PDFium's fresh text cache is an internal ownership check, never the independent output oracle. No PDFium self-reopen certifies the output. A PDFKit rewrite after the full save is deliberately absent: this T016 gate qualifies PDFium editing, while T017 owns platform transitions.

## Parent execution and honest exits

1. Add only `ContentQualificationTests.swift` to LDUPdfTests in the canonical project and execute its six methods for native behavioral RED. New modes are looked up by raw string; on current canonical they are absent and the actual existing no-edit roundTrip runs. Positive tests then observe unchanged text/image, and refusal tests receive a stage rather than their required error. Fixture/platform refusal instead is still a failed gate, not a skip or a reason to weaken assertions.
2. Integrate the worker files and the four shared-file changes from `HANDOFF/shared-proposals/content-edit-probe.diff` serially. No pbxproj/Info.plist/entitlement diff is supplied; the parent handles membership through Xcode. The existing shared bridge header is already imported into Swift, so no separate bridging-header edit is necessary.
3. Execute the same methods for GREEN or retain FAIL with actual output/error artifacts. A positive-path refusal is failure. The paired resource-loss and stale-handle tests require their exact errors and an empty stage, not just any failure. Run the full current foundation/unit/integration selection serially after the targeted methods, under the parent's authority.
4. Record actual toolchain/OS/hardware, pinned dependency identity, signed host/worker profile, each executed/pass/fail/skip count, xcresult/log paths and SHA-256 of captured input/output/evidence. These entries are all pending; source checksums in HANDOFF are not runtime evidence.

Expected candidate outcome is GREEN for the six bounded methods, subject to native compilation and strict preservation checks. If PDFium drops an unused font, renames existing resource keys, alters Info, changes extraction order/pixels or does not expose the synthetic Type3 fixture as expected, retain a real FAIL. This gate does not qualify general paragraph reflow, RTL/CJK/ligature shaping, rotated/clipped edits, arbitrary embedded-font substitution, all image commands, SessionStore commit/undo, UI, Save As publication, signing, hostile-file containment, responsiveness or release. Those require their owning downstream tests; E2 acceptance must be bounded accordingly.


## Native results (parent, 2026-11-11)

Scope gate: DEBUG edit probes and synthetic tests only, private stage only; no file-handling machinery added.

Integration: test file added to `LDUPdfTests`; three files added under `LDUPdfDocumentWorker/EditProbe/`. The four-file shared DEBUG diff was applied; three hunks conflicted with the T017/T019 changes (`FoundationStageValues.swift`, `FoundationStageService.swift`, `PDFiumQualificationJob.mm`) and were merged by hand keeping all lanes' modes. No compile fixes were needed.

| Run | Result | Evidence (`Documentation/Evidence/Resume20/`) |
|---|---|---|
| Test file only, product unchanged | 0 / 6, behavioural (old text still present, no edit) | `t016-first-run-red.xcresult` |
| Candidate probes + shared diff | 2 / 6 | `t016-candidate-run.xcresult` |
| Existing 16 suites with all lanes integrated | 456 / 456 | `all-lanes-regression456.xcresult` |

Passing: stale native selection/text-handle refusal after removal (`revisionConflict`, no stage), and the paired case where a real edit plus a changed untouched image is refused.

Failing:
- Text replacement, shared-image occurrence replacement and the saved-edit selection-token test: the edit is refused with `fidelityRequiresReview`, so no stage is produced. Which check refuses (the edit-delta resource rule or the full preservation inventory) has not been diagnosed; no diagnostic label was captured.
- Subset missing-glyph test: the product assertions now hold, but the fixture self-check at `ContentQualificationTests.swift:331` fails (PDFKit does not extract "A" from the synthetic Type 3 font). That is a test-oracle problem to fix before this criterion can be decided.

Not done: diagnosis of the refusals, independent review by the parent, UI tests, Release build. No comparator or criterion was changed.

## Resume21 — bounded diagnosis and oracle correction (2026-11-12)

Scope sanity repeated for T016: edit-feasibility diagnostics and synthetic oracles only. Open/Edit + Save As a new copy, selected-only unsandboxed host, sandboxed descriptor-only worker, one operation, private stages and no-overwrite publication remain unchanged. No source publication or file-authority infrastructure was added.

The existing Type3 self-check incorrectly required PDFKit extraction of `A`. It now independently checks the actual font's only-A encoding, widths, matrix, exact CharProc and ToUnicode stream, verifies the page paints that character, and compares CoreGraphics pixels against a blank-glyph fixture with an independently drawn rectangle. The existing explicit missing-Z review/error/no-stage assertions remain. This test passes natively; it does not qualify general Type3 extraction or substitution UI.

Fixed post-refusal diagnostics identify the first failure of positive text/image edits as an added page-resource category: `resource-ExtGState`, `difference-added`, `structure-resources`. The original strict `requireUntouchedResources` comparator and native producer are unchanged. This classification does not prove semantic equivalence of the new dictionary or absence of later differences. The saved-token positive is blocked by the same failed edit, not an independently demonstrated token-validator defect.

The deliberately corrupted-image case also reaches that added-resource refusal first. Its method passes, but isolated untouched-image-loss detection is **NOT DECIDED** until the positive edit succeeds and the loss case reaches its own cause. Do not promote the generic error/category assertion to that stronger claim.

| Native run | Passed | Failed | Skipped | Not run | Durable evidence under `Documentation/Evidence/Resume21/` |
|---|---:|---:|---:|---:|---|
| Initial reproduction | 2 | 4 | 0 | 0 | `t016-baseline-red.xcresult` |
| Oracle correction + fixed diagnostics | 3 | 3 | 0 | 0 | `t016-oracle-diagnostics.xcresult` |
| Final T016 selection, capture helper removed | 3 | 3 | 0 | 0 | `t016-final.xcresult`, `t016-final-attachments/` |
| Pre-existing 16-suite regression, separately selected | 456 | 0 | 0 | 0 | `regression456.xcresult` |

BuildProject succeeded on the final source. RunSomeTests used the canonical project and actual signed-worker test path on arm64 Mac Studio, macOS 27.2.1. Test inventory remains stale relative to earlier source migrations; these selected executions, not discovery cleanliness or whole-suite acceptance, support the counts above.

Actual synthetic source PDFs are retained as XCTest attachments; the default fixture is 2,322 bytes, SHA-256 `bf41b068186eb3fd173cd3bfadb16bfa16be99fcc1865bb0f8b6050a753aeff9`. Candidate output bytes and full inventories were **not** captured: RunCodeSnippet reports `Previews not supported for LDUPdfDocumentWorker`; a synthetic-hash-gated NSLog attempt produced no retrievable persisted or live events. That unsuccessful helper was removed rather than adding file authority or an alternate protocol. No output-equivalence claim follows from these attempts. Details: `Native/LDUPdf/LDUPdfDocumentWorker/EditProbe/T016CaptureSnippet.md`.

Remaining gate: obtain actual before/after candidate bytes and inventories through an approved native evidence route, inspect the added graphics state and later differences, then fix the producer or seek explicit consent for a narrowly proven admission-rule change with paired loss coverage. Do not permit arbitrary ExtGState additions to obtain GREEN. T016 remains unchecked; T017–T019 retain their existing failed/blocked results; T020 onward were not started. UI, normal-product signing requalification, Release/notarization and FoundationExit were not executed in this resume.

Independent source review `deleg_aeca4092` (`gpt-6.1-sol`) found no new blocking defect in this bounded diagnostic/oracle correction. It verified fixed/whitelisted diagnostics and cap enforcement, the independent structural/render only-A oracle, and strict resource admission. Its P2 finding is the existing masked paired-loss test (`ContentQualificationTests.swift:96–103`), retained as NOT DECIDED rather than falsely accepted. It did not independently rerun native tests or grant E2 acceptance. An earlier `auto` dispatch failed before execution and supplies no review evidence. See the continuation handoff for the reviewer transcript locator.
