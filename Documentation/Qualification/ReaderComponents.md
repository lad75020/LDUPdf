# T025–T027 — Reader component acceptance

## Disposition and scope

**T025, T026 and T027 are accepted as bounded implementation components.** This is not full US1, native PDFView/menu/panel integration, full encrypted-reader workflow, advertised platform/performance/privacy corpus, full-scheme GREEN, notarization or production-release acceptance. T028–T030 are unstarted.

The active task scope is explicit Open/Edit + Save As a new copy, using the unsandboxed main app and independently sandboxed worker. Source descriptors remain read-only, new-copy collision protections remain enabled, SDK objects stay within the existing serial native lane, and no new process, authority broker, retained grants, scan, backup, publication journal, recovery framework or source autosave was introduced. No commit, push or history rewrite occurred; the pre-existing dirty master checkout was retained.

Historical RED runs, failed assumptions, source proposals and superseded dispositions remain in `Documentation/Evidence/T025-T027/`, including `pre-closure-ReaderComponents.md`. They must not be read as the current disposition. Evidence names below are relative to that directory.

## T025 — State and routing

The MainActor observable view model holds immutable session/presentation values; fences stale/foreign results around awaits; uses exact operation UUIDs for cancellation, save, close, recover and undo/redo; and keeps busy until the operation actually ends. Failed/uncertain save neither clears dirty state nor closes the document. Recovery does not replay work. View changes remain presentation-only.

Initial genuine routing RED and 13-test GREEN are retained. The current **14 model selectors pass** in `final-reader-80-green.xcresult`. Independent initial review and parent-verified source hashes accepted this component. These controlled action tests alone do not qualify PDFView policy or real UI commands.

## T026 — Signed worker queries

Literal phrase search, finite PDF-space geometry, deterministic order, nonwrapping step, stable page jumps and committed-outline navigation use admitted original bytes and revision/manifest-bound values. Cache entries contain bounded value data, not SDK objects or credentials. Read-only queries write neither source nor stage bytes.

Initial review found M1: outer inspection authenticated encrypted bytes, but the query adapter reopened them without the operation-local credential. Native tests genuinely reproduced **2 positive RED failures and 1 passing negative**. The fix routes the existing ephemeral credential through `PDFKitStage.authenticated` on the same original bytes; both search and step enforce authored copy permission before SDK/cache work, including the owner role. All **8 signed query selectors pass**, including user/owner search/step/jump, precise missing/wrong-credential errors and authored copy-denial controls. `t026-M1-rereview.md` accepts this bounded component; the parent reconciled its three exact source hashes and later protected regressions. This is not evidence for the separate full encrypted Open/Edit/Save workflow.

## T027 — Actual outline stages and original-bound conservation

PDFKit edits actual native outlines, captures before/after stable-identity preorders and serializes the actual generated payload. Native byte captures demonstrated that ordinary new-root serialization omitted outlines; page-neutral invalidation emitted forward nodes with incomplete links and also rewrote unrelated font descriptors. No refused stage was counted as a positive.

Two explicit owner approvals were refined and immediately propagated through the active Spec Kit artifacts before implementation: first bounded generated-link normalization, then outline-only application into the preserved original PDF graph, including verified destination page remapping. All 100 task IDs and dependency/trace structure were preserved. This is not general qpdf authoring, permission bypass, missing-selected-payload restoration or an unselected-data waiver.

The existing in-worker qpdf library binds original and actual generated outline graphs to native before/after identities. Retained original dictionaries and arbitrary attributes survive; selected renamed titles come from actual SDK objects; new actual SDK destinations refer to the original page at the verified ordinal. Only the authorized selected delta and derived structural links/counts change. Original malformed/ambiguous or unsupported profiles refuse. Separate CG topology, expected-delta/ID/anchor/attribute checks, page/stream/metadata/permission inspection and private staging admission still gate every receipt. Reachable non-outline graph conservation and serialized readback are checked; this is not an independent byte-identity claim for all unreachable objects.

### Exact color representation

Captured original/applied bytes contained identical decimal `/C` tokens but different whitespace; CoreGraphics returned a one-ULP difference for the final component. The raw PDFs and native numeric probe are retained in `t027-color-diagnostic-pdfs/` and its associated receipt. No epsilon, rounding, Float32 comparison, ignored color key or valid-fixture whitespace workaround was adopted.

`ReaderOutlineColorTokens` is an independent, invocation-local, bounded byte lexer/resolver. It follows the active terminal classic xref and owning catalog/outline dictionaries, rejects duplicate decoded names/ambiguous references/cycles and unsupported revision/container/encryption profiles, and checks preorder parents/counts against CG. Exact direct numeric-token identity is mandatory for every retained top-level node `/C`, **even when CG numbers already compare equal**. Only that proven attribute receives a local comparison tag; nested/private colors, `/F`, strings, destinations and other payloads remain under exact comparison. The worker source is a relative same-repository link to the one authoritative pure helper; no project membership edit or duplicate verifier was introduced.

The classic-xref color profile is explicit, not universal PDF support. Inputs without retained `/C` do not acquire that extra container restriction. Parser/native allocations and cancellation remain bounded/contained by documented limits and the existing watchdog; no measured universal RAM ceiling or instantaneous cancellation is claimed.

### Targeted loss controls

Three DEBUG controls mutate **actual final candidates after producer checks and before independent verification**: retained C `0.6` to a distinct long decimal, `/F 2` to `3`, and nested `/FixturePrivate/Parent/Value` to a different string. The mutant performs one target assignment, checks complete root/Info serialization preservation and freshly reparses target/non-target canaries. A missing/failed mutant returns `verificationFailed`, not a fabricated fidelity refusal. Paired signed positives, exact `fidelityRequiresReview`, cleared payloads, zero stage bytes, unchanged original, native balance/cleanup/drain and a fresh successful operation on the same client all pass. Generic metadata damage does not substitute for these target-field controls.

`worker-independent-review.md` found no concrete High/Medium defect in the frozen bounded production core. `worker-review-reconciliation.json` verifies the seven exact reviewed production regions and whole supporting files remained unchanged; later additions are DEBUG controls and test cleanup. The parent directly inspected and executed those additional controls. Original T017 prefix and other accepted exceptions remain unchanged.

## Canonical host/store/export composition

`ReaderDocumentService` binds the same canonical store, scheduler and worker client used by the production `ReaderTests`; it does not seed a fixture-returning substitute store. Reservations span stage verification, canonical commit, owned cleanup and new-copy publication. Confirmed publication receipts survive a later saved-state CAS failure without automatic replay, output deletion or fabricated clean state.

Operation-specific private I/O pins a no-follow root descriptor, uses descriptor-relative leaves, verifies namespace/identity/owner/mode/link-count bounds and closes handles once. **12 signed host selectors pass**, including actual bookmark history/undo/redo/Save Copy/independent readback/close/reopen, stale/cancel/moved/changed/denied selected inputs, reservation holds, failed post-receipt CAS, public abort followed by explicit recovery with no replay, and root/leaf substitution controls. The **9 original T024 contract selectors** and **4 reader integration selectors** also pass against the actual same-store binding.

`host-independent-review.md` accepts the bounded ordinary-document composition with no new High/Medium host defect. Same-UID checkpoint tests are not universal race/power-loss proof; adjacent `fstatat`/`unlinkat` cannot atomically exclude every concurrent same-UID swap. No extra authority framework was added to obscure that limit.

## Current execution, profiles and fingerprints

- `final-reader-80-green.xcresult`: **80 passed, zero failures/skips/not-run**, across model, query, ordinary bookmark, independent verifier, exact-token tests, production contracts/integration and host workflows. The two capture-only diagnostic selectors were retired after retaining their exact witness sources/PDFs; they are not counted in this final 80.
- `final-protected-409-green.xcresult`: **409 expanded executions passed**, comprising the **404 protected foundation regressions plus 5 signed color selectors**. The five overlap the reader selection; do not add these counts as distinct selectors. The latest run includes nested private-Parent corruption and the complete mutant serialization check.
- Normal `BuildProject` passes. `normal-reader-closure.json` and `normal-reader-closure-products/` verify strict signatures, Hardened Runtime, unsandboxed Development Debug host, independently sandboxed worker, no temporary file/Mach lookup test exceptions, and identical standalone/embedded worker bytes. Earlier failed `normal-reader-final.json` remains: the build had left a test-injected embedded copy. Only that derived copy was retired, then Xcode recopied/signed the normal worker; no manual signing or entitlement/project-setting weakening occurred.
- `final-source-hashes.json` is reconciled to the current native source, with earlier manifests retained. `worker-review-reconciliation.json` and the host's six parent-verified hashes bind review claims to actual source; no source-only child claims substitute for native results.
- `release-closure-build.xcresult` / `.log`: current-source arm64 **Release-configuration build/link succeeds**. It is development-signed and not production Release/notarization acceptance. The earlier initial Release linkage receipt remains historical.

## Explicit remaining feature gates

Protected outline mutation/navigation and the full encrypted-reader host workflow remain unsupported/unqualified in this bounded component profile; T026's operation-scoped encrypted query passes do not establish them. Existing T077 protection services and T080 unlock/protection controls retain that follow-up. There is no permission waiver, decrypted-output substitute or retained-secret cache. Unknown/unsupported input profiles continue to refuse.

T028/T029 native UI, actual panels/TCC/VoiceOver/PDFView behavior, T030 complete reader-story acceptance, performance/corpus/privacy matrix, full scheme, advertised platform matrix and T097 production distribution remain open. Component acceptance does not close those tasks or US1.
