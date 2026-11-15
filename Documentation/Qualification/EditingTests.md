# EditingTests qualification record — T031 (tests-first, intended RED)

Task: T031 (specs/001-macos-pdf-editor). Status: test task complete as intended RED; editing implementation NOT started. Full receipt: `Documentation/Evidence/T031/status.json`.

## What exists
- Shared value-only editing contract (`OperationValues.swift`): closed single-key `EditingCommand` (18 cases: hit-test, text add/change/format/remove, image add/replace/crop/rotate/move/extract/remove, link add/change, attachment add, presentation set/remove, metadata set, page-crop), bounded validating values (`TextStyleValue`, `LinkTargetValue` http/https-only, `PresentationSpecValue` with Bates presence rules, `MetadataFieldsValue` absent-vs-empty explicit), closed-admission results (`EditingHitTestResult`, `EditingMutationResult`), admitted under `DocumentCommand.content` with full decode admission; existing worker/foundation guards fail closed on the tag.
- `LDUPdfTests/Contract/EditingTests.swift`: 11 contracts. RED at the test-local unavailable editing binding over the real production-backed reader service (`contracts-red.xcresult`: 5 failed at genuine providerUnavailable / refusal-code mismatch, 6 passed incl. wire admission sweep of all 18 commands and results).
- `LDUPdfUITests/EditingWorkflowTests.swift`: 4 native scenarios, all RED at their first missing editor control after real Cmd-O panel opens (`ui-red-r2.xcresult`).
- Fixtures: module-local `EditingOwnedFixtures` (per module) with independent PDFKit readback; links.pdf hand-authored classic-xref (PDFKit link /AP output is outside the shipped reader's admission profile).

## Green conditions (T032+)
- Replace the unavailable binding with real editing services; UI gates gain real controls.
- Re-author `unchangedOnTeardown` in EditingTests tests 2 and 3 to assert committed state (review finding 1; legitimate GREEN-phase re-authoring).
- Downstream assertions beyond each first gate then become reachable and must pass with preservation checks.

## Out of scope / open
- 12 pre-existing reader tile/snapshot failures (PDFSnapshotViewTests ×6, ReaderTileQualificationTests ×6) reproduced identically on the pre-T031 tree (`ab-preregression-reader-suites.xcresult`); owner triage required before US1 regression health is claimed.
- `ReaderDocumentShellTests` light/dark pixel comparison observed flaky once (passed on A/B rerun).
