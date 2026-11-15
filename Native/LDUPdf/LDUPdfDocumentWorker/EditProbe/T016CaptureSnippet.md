# T016 capture attempts — unavailable, not output evidence

Native parent execution on 2026-11-12 confirmed the first rejection branch:
`edit-untouched-loss`, `resource-ExtGState`, `difference-added`, `structure-resources`.
The positive text/image probes and paired-loss probe all encounter that branch.
This is not proof that the added dictionary is semantically harmless, nor that
there are no later differences.

`RunCodeSnippet` on `LDUPdfDocumentWorker/EditProbe/ContentEditProbeStage.swift`
returned `Previews not supported for LDUPdfDocumentWorker`. The audit target
has no bridge linkage. No project membership/build settings were changed and
no parallel application or standalone native build was created.

An exact-synthetic-input-only DEBUG NSLog capture was tried through the canonical
worker. Its guard matched the source independently exported from XCTest:
2,322 bytes, SHA-256 `bf41b068186eb3fd173cd3bfadb16bfa16be99fcc1865bb0f8b6050a753aeff9`.
The standalone and embedded built workers were byte-identical and contained the
capture marker. Nevertheless, neither `log show` (default and info/debug) nor a
live `log stream` spanning a native run exposed any capture events. Cause is not
established. Empty logs are NOT captured output or preservation evidence.

The unsuccessful capture helper and call were removed. There is no remaining
artifact logging, alternate worker selector, filesystem permission, new XPC
payload or capture framework. Fixed bounded fidelity diagnostics and synthetic
source/diagnostic XCTest attachments remain. The strict comparator is unchanged.

Durable native receipts and exported attachments are under
`Documentation/Evidence/Resume21/`. Final bounded results: ContentQualificationTests
3 passed / 3 failed / 0 skipped / 0 not run; existing 16-suite regression
456 passed / 0 failed / 0 skipped / 0 not run. E2-edit remains FAIL, T016 unchecked.

## Continuation boundary

Before changing the comparator, capture the actual candidate PDFs and complete
before/after inventories using an approved native debugging/evidence route.
Inspect the added graphics-state entries and all subsequent differences. Prefer
a preservation-correct producer fix. Any admission-rule change requires the
existing paired-evidence and owner-consent gate; do not simply permit arbitrary
ExtGState additions. The existing paired-loss pass is masked by the earlier
added-resource refusal and is not isolated detection evidence.

Repeat task-scope sanity before resuming: Open/Edit + Save As a new copy,
selected-only unsandboxed host, sandboxed descriptor-only worker, one operation;
no broker, backup, publication journal or custom crash recovery.
