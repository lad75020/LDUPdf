# Task-generation review and validation

Scope: generated implementation backlog only, not application or dependency acceptance.

## Independent semantic review

Reviewer reference: `deleg_f92c87a7` (read-only architectural review).

Three blocking findings were returned and addressed:

1. **Permissions too late (T015/T077):** moved shared `PermissionAuthorizer` and actual service/worker permission dispatch checks into T015 foundation. T023 now requires signed denied-role service/worker tests before any story. T077 owns protection creation/removal and reuses the foundation authorizer, not the initial enforcement implementation. The 2026-11-29 owner disposition narrows T077 closure to tested hosted Apply; removal and wider qualification are deferred in `technical-debt.md`.
2. **Text direction ambiguity (T060):** now explicitly owns both RTF/TXT -> PDF and PDF -> RTF/TXT, Unicode/reading order/RTF styles and independent validation. T053/T067 cover all formats.md directions.
3. **Signed-document warning too late (T015/T071):** shared mutation preflight now detects existing certificate signatures and requires invalidation warning/consent before any mutation, including early editing/review/pages. T003 includes signed synthetic fixtures, T023 verifies the preflight; T071 reuses rather than duplicates it.

Parent inspected the findings, revised the exact task definitions and regenerated the manifest. A follow-up review should be tied to the final artifact hash, not presumed from the initial review.

## Mechanical checks

Run from repository root:

```sh
python3 specs/001-macos-pdf-editor/validate-planning.py --stage tasks
uv run --with pyyaml python specs/001-macos-pdf-editor/validate-tasks.py
```

The first command validates unchanged design coverage with a stage-specific tasks-present check, writing `task-design-validation.json`. Default planning mode retains its historical tasks-absent check. `planning-validation.json` remains the archived Phase 0/1 snapshot, not a current-stage report.

The second validates actual Markdown checklist syntax against `task-manifest.json`, contiguous unchecked IDs, phase/story labels, concrete relative paths, backward-only acyclic predecessors, foundation/E1/E2 ancestry, active FR/SC traceability, independent-test sections and per-story file-disjoint parallel waves. It parses current hooks without evaluating conditions; no before_tasks/after_tasks hooks are registered. It writes `task-validation.json` with computed counts and artifact hashes.

These checks do not establish output fidelity, runtime safety, signing, usability, language recall or release readiness. All 98 implementation tasks remain unchecked. Actual signed native builds/tests, capability qualification, independent forensic validation, human usability and installed-artifact evidence remain implementation work.
