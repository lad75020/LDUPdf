# Project Agent Guide

## Operating model
- Keep the active Spec Kit feature as the delivery source of truth.
- Resolve `.specify/feature.json` and use its `feature_directory` before acting on a feature.
- Read that feature's `spec.md`, `plan.md`, and `tasks.md`; also read `research.md`, `data-model.md`, `contracts/`, and `quickstart.md` when present.
- Before **every Spec Kit task implementation**, including resumes and transitions to another task ID, first sanity-check the active specifications for superfluous file-handling functionality. Only then run the `speckit-implement` workflow or delegate source work. Prefer standard macOS APIs and the smallest code needed for the approved **Open/Edit + Save As a new copy** workflow; in-place replacement and custom crash recovery are deferred. Keep essential original/no-overwrite/selected-access safety, but do not build unnecessary file-access, coordination, monitoring or recovery infrastructure because an old prototype or test expected it. Reconcile approved scope changes before coding; ask before changing an unapproved requirement. Record the outcome briefly in the existing task evidence, not a new process framework.

## Skill routing
- LDUPdf application work is not confidential. Use the active Hermes profile's configured mixture-of-agents models, with the requested Codex model for coding and an independent reviewer; do not route this project to local/Gemma models. Ollama `gemma4:e4b` is reserved for confidential work, not this project. Credentials and signing secrets remain protected regardless of project classification.
- Follow `macos-development` for native platform/architecture/API guidance and `swift-development` for Swift language, concurrency, ownership and performance recommendations; load their relevant modules when the task needs them.
- Use `macos-design` and its applicable layout, interaction and visual-design references for macOS UI work, preserving native controls, keyboard/accessibility behavior and light/dark appearances.
- Use `snapshot-test-setup` when adding or changing meaningful UI screens/states or preventing visual regressions. Target macOS, reuse the preview/state harness, pin the rendering environment and review intentional baseline changes; do not add snapshot dependencies or visual-test scaffolding to unrelated file-I/O tasks merely because the skill is available.
- Apply these skills within the owner-approved product and host/worker boundary; generic recommendations do not override explicit scope or automatically re-enable main-app sandboxing.
- Use `speckit-specify`, `speckit-clarify`, `speckit-plan`, and `speckit-tasks` to define, refine, plan, and schedule work.
- Use `speckit-implement` to execute `tasks.md` in order. Do not mark a task complete until its required verification passes.
- Immediately after `speckit-refine-update` ends, load and execute `speckit-refine-propagate` on the same feature before implementation or the final handoff/report. Propagate approved scope changes, preserve truthful task statuses, and verify traceability/DAG consistency; if nothing changed, verify a no-op rather than adding unnecessary edits. Merely recommending or loading the skill is not execution. This trigger follows refinement, not `speckit-implement`.
- Use `speckit-gstack-bridge` for GStack plan/product/engineering/design reviews, code review, web QA, iOS QA, visual design review, release readiness, or deployment checks. Give it the active Spec Kit artifact context.
- For iOS device or cloud QA, confirm the target platform and required access before connecting.
- Treat GStack findings as evidence, not a competing specification. Reconcile approved scope changes into `spec.md`/`plan.md`, remediation work into `tasks.md`, and verified test evidence into `quickstart.md` or the project's QA record.
- Do not use a generated GStack plan to replace the active Spec Kit contract, and do not close tasks solely because a GStack report was produced.

## Jev decision support
- Use `jev_evaluate` only when a task needs a finite semantic judgment that code or direct evidence cannot reliably settle—for example, routing an ambiguous request, ranking clearly defined alternatives, or checking a claim against supplied evidence.
- Put the relevant evidence in `state`. Ask one narrow `noul`, `choice`, or bounded `score` question per judgment; include a no-match option when appropriate.
- Use it at a meaningful decision point, not on every turn. Skip deterministic checks, arithmetic, routine low-stakes choices, and open-ended writing.
- Treat the result and its confidence as advisory. Verify important conclusions against source evidence; keep authorization, approval, thresholds, calculations, and side effects under project policy and code.
- If the tool is unavailable or uncertain, continue with explicit reasoning or request review. Never silently treat a missing Jev result as approval.
- Send no credentials or unnecessary private project data. Calls may incur provider usage.

## Guardrails
- The owner-approved direct-distribution architecture uses an **unsandboxed main app and an independently sandboxed PDF worker**. Keep signing, Hardened Runtime, notarization, read-only source descriptors and Save As new-copy/no-overwrite protections. Use ordinary main-app Open/Save URLs and filesystem permissions/TCC; do not rebuild host Powerbox, security-scope/bookmark or directory-grant workarounds. Broader host account access does not authorize scanning or changing unselected files. Requalify this boundary before treating earlier sandboxed-host evidence as current.
- Follow the repository's local architecture, security, and test instructions in this file.
- Make the smallest justified change, run the relevant checks, and report the evidence.

## GBrain Search Guidance (configured by /sync-gbrain)
<!-- gstack-gbrain-search-guidance:start -->

GBrain is available for semantic searches over stored project knowledge. LDUPdf's product purpose and scope are recorded at `projects/ldupdf`; use `gbrain search "<terms>"` or `gbrain query "<question>"` for these questions.

GBrain code search is worktree-scoped. Before using `gbrain code-def`, `code-refs`, `code-callers`, `code-callees`, or code `query` results in this repository, verify that the repository-root `.gbrain-source` pin exists and points to an indexed code source. If the pin or indexed pages are missing, use Grep for code lookups and run `/sync-gbrain` to refresh the code source.

Grep remains right for known exact strings, regex, multiline patterns, and file globs.

<!-- gstack-gbrain-search-guidance:end -->
