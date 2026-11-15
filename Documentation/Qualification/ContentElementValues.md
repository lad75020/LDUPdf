# T032 content/presentation values — qualified

T032 is checked after native BuildProject(buildForTesting), **19/19** new ContentElementTests methods and a separate **26/26** protected domain/contract selection passed; zero failures, skips or not-run methods in either selection. Independent read-only review accepted the exact source hashes without blocking findings. Full receipts, complete readable xcresult bundles and scope: `Documentation/Evidence/T032/`.

`Native/LDUPdf/LDUPdf/Domain/ContentElement.swift` supplies validated immutable Codable/Sendable content selectors, text/font support requirements, image occurrence/resource descriptors, safe link/attachment metadata, editability/permission admission, finite invertible transforms and presentation tags/origins/ranges. Existing T031 shared wire contracts are unchanged. No file service, UI, backend, dependency or signing change was introduced. Standard Open/Edit → Save As new-copy safety remains mandatory.

This qualifies value behavior only. Tests were authored first but no executed T032 RED cycle is claimed. Actual worker integration, font shaping/reflow, PDF mutation/conservation, extraction and ordinary user editing remain T033–T038. New app-domain values are not yet adopted by worker source or bound to hit-test results.

## Successor handoff

Next task: **T033**, text editing service. Re-run the per-task file-handling simplicity gate against current specs and relevant contracts before implementation; no extra access/recovery infrastructure. Reuse existing single signed worker, selection/revision/permission checks and validated revision pipeline. Adopt shared domain source into the worker only when required, via Xcode tools; native build-for-testing must pass before behavioral qualification.

- T033 must qualify public PDFium text add/change/format/remove and Core Text reflow, true original object removal, handle invalidation and GenerateContent/full-save; separately establish actual font availability/glyph coverage/substitution preview and output conservation. Domain `.none` is not font/rendering evidence, and preview-required/unsupported fonts currently refuse authorization.
- T034–T036 consume the same values for image/link/attachment/presentation operations. Intrinsic image crop is normalized unit-square before transform; coordinate mapping must be explicit and tested. Resource IDs/declared attachment byte counts confer no file authority. Presentation tags are metadata, not authentication; obtain them from actual objects and never infer watermark identity from appearance. Imported presentation selections are explicit, one selector per page in exact requested order.
- At real editing-service GREEN convergence, re-author T031 EditingTests tests 2/3 teardown assertions to validate committed state rather than unchanged state. They are unchanged here because no mutation binding exists yet.
- T031's five positive service methods remain intentionally RED and four UI controls remain unavailable. No new run of those gates is claimed. The earlier 12 reader tile/snapshot failures remain separately recorded and unmodified. Neither full-suite GREEN nor US2 completion is claimed.

No T033+ source started, commit or push performed by T032. No before_implement or after_implement hook is configured.
