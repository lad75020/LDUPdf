# T020 — RuntimeOutputVerifier qualification

Status: **T020 accepted as a bounded generated-raster verifier component.** Both independent-review Medium findings are resolved and verified; no new substantiated High/Medium finding remains in the final static review. This is not redaction/UI/release acceptance.

## Scope sanity

The verifier is essential protection for a future fresh raster redaction output, not a general PDF parser or new file-handling framework. It consumes in-memory bytes on the existing worker lane. No URLs, file grants, staging/publication journal, replacement/backup/recovery machinery, dependencies, networking, additional worker, or lifecycle owner was added. Ordinary selected-file Open/Edit + Save As a distinct no-overwrite copy is unchanged. T016/T017 owner-accepted exceptions remain unchanged.

## Implementation

Worker-only `Native/LDUPdf/LDUPdfDocumentWorker/Verification/`:
- `RuntimeRasterValues.swift`: binding, ordered page/geometry/pixel/mask expectations, limits and value-only receipts/errors.
- `RuntimeOutputVerifier.swift`: admission, checked size accounting, cancellation, hashes and mask checks.
- `RuntimeRasterPDFScanner.swift`: bounded complete object spans, lengths, classic xref/trailer/end accounting.
- `RuntimeRasterProfile.swift`: exact generated grammar, complete inventory/reference/geometry/coverage allowlists.
- `RuntimeRasterNative.swift`: independently decoded expected PNG and actual raw RGB through ImageIO BMP, plus CoreGraphics/PDFKit geometry and actual rendering comparisons.

The accepted generated profile is intentionally narrow: canonical PDF 1.4, a flat page tree, one opaque uncompressed DeviceRGB8 image and one exact full-page image invocation per page, no extra objects/streams/keys/comments/strings, filters, masks, metadata, fonts, attachments, annotations, actions, history, unaccounted gaps or trailing bytes. Every raw pixel must equal the independent sanitized raster. Selected mask pixels must have the prescribed fill even if image hashes otherwise agree. Unknown structure fails closed. The verifier does not reuse PDFium/qpdf or a producer's inventory.

Hard caps include 32 MiB PDF, 64 pages, 194 objects, 8,192 per dimension, 8,000,000 pixels per page, 10,000,000 aggregate pixels and 96 MiB accounted working buffers per page. Actual accepted size also depends on simultaneous caps. These are bounded prototype limits, not whole-format support or a measured hard RSS bound for Apple's native internals. At most one page's decoded buffers are owned at once. Callers may only lower caps. The existing worker watchdog remains responsible for a noninterruptible framework call.

The complete profile and API/error precedence are preserved in `Documentation/Evidence/T020/red-candidate/DESIGN.md`; implementation notes are in `green-candidate/DESIGN-NOTES.md`. The returned binding checks the independently supplied operation/revision/base hash, but does not establish consent or source authentication by itself. T021 owns those integrations; the caller must not manufacture its independent binding from the manifest alone.

## Executed native evidence

All builds/tests used BuildProject/RunSomeTests in the canonical LDUPdf scheme. No shell compiler, alternate project, signing relaxation or test assertion weakening was used.

| Selection | Passed | Failed | Skipped | Not run |
|---|---:|---:|---:|---:|
| Independent ImageIO and CG/PDFKit fixture controls | 2 | 0 | 0 | 0 |
| T020 complete RED class with fail-closed stub | 3 | 51 | 0 | 0 |
| T020 identical complete GREEN class | 54 | 0 | 0 | 0 |
| Protected pre-existing regression before GREEN | 456 | 0 | 0 | 0 |
| Same protected regression after GREEN | 456 | 0 | 0 | 0 |

RED was genuine executed behavior, not a compile/link/discovery failure. The 54-method test source was unchanged through RED and GREEN (SHA-256 `da6e605d9d7f122463ef045aa9f0f543260e72d48448b6769a8f3d0488c7b791`). Test Support symlinks compile the exact worker source in the test bundle; production app membership excludes all verifier files. Compiler SwiftFileLists prove the worker/test ownership. The protected selection excludes the content/platform/Office/OCR qualification classes and UI; it is not a whole-scheme claim. Prior T016/T017 exceptions are not resolved by these results.

Receipts, copied summary/console/xcresult bundles and frozen source hashes: `Documentation/Evidence/T020/`. See `red-receipts.json`, `green-receipts.json`, `baseline-source-hashes.json` and `green-source-hashes.json`. All 86 pre-existing source hashes were unchanged at the post-GREEN readback.

Normal BuildProject after tests passed (`BuildProject-Log-20261113-010407.txt`). `normal-product-profile.json` records exact artifact readback: main app unsandboxed, standalone/embedded worker independently sandboxed, Hardened Runtime and strict signature verification successful for all three; standalone and embedded worker executable hashes match. These are Apple Development Debug products, **not** Developer ID/notarization/release acceptance. Existing bundled analysis-resource cleanup remains separate.

## Pending and excluded claims

- Independent production review completed without a substantiated High/Medium finding in its bounded static scope. The separate test/oracle review identified two Medium gaps; both were remediated with executed controls and reconciled by `Documentation/Evidence/T020/final-review.md`. Initial failed review dispatches provide no verdict. The original findings and prior results are preserved, not rewritten into successes.
- This verifier is compiled into the signed worker; its automated contract tests execute identical source inside the native test target. No T020-specific end-to-end worker request, T021 raster producer/consent integration, final destination publication, or UI flow is claimed.
- No irreversible redaction feature, external forensic qualification, full E2/FoundationExit, minimum-OS/hardware matrix, peak native RSS, privacy capture, notarization or release claim follows from this receipt.
- `tasks.md` T020 is checked for this component's verified scope. No T021+ implementation is included in this acceptance.

## Review remediation and final acceptance

The unchanged original 54 tests passed with 14 appended controls. Actual review RED: **57 passed, 11 failed, zero skipped/not run** (summary `21C8BED2-5D49-4581-8DC3-57ACD534752C`). The failures demonstrated actual false acceptance of bounded, valid zTXt/iTXt/iCCP metadata and ignored post-native perturbations, not missing APIs or broken fixtures. GREEN and post-mutation restoration both passed **68/68**. The appended test source was identical across this RED/GREEN transition (SHA-256 `67d2e389693074d5a3ffda94803397a84b8468971b1b72ecb9f0ba99307daebb`). Original transform selectors remain, with comments accurately identifying their earlier structural-coverage refusal.

PNG admission now accepts only IHDR, optional single bounded sRGB, optional exact 56-byte generated eXIf template with IHDR-bound dimensions, consecutive IDAT and terminal IEND. Everything else refuses before any verifier ImageIO call; no metadata stripping/repair is used. Ordinary ImageIO encoder output and multiple dimensions remain positive controls. This is a generated oracle profile, not arbitrary-PNG support or proof of native memory exhaustion.

Synchronous per-call DEBUG observations follow actual native source/properties/decode/draw work. A Boolean request flips one normalized returned RGB channel after real native work; callbacks receive no pixels, hash or file authority and never escape the call. The normal entry remains unhooked and shares the same verification pipeline. New negatives prove precise pixelHashMismatch/renderMismatch and native-stage prefixes, including page two. PNG/BMP decoder bypasses, each renderer replaced by an expected hash, and both renderers replaced together were applied at real production callsites with synthetic observations. The focused tests still failed behaviorally because verification incorrectly returned evidence. All five configurations were removed and exact GREEN source hashes restored before the final **68/68** run (`4C8B7ED7-B536-4AA1-A037-6E6641ECDBEA`). See `mutation-receipts.json` and archived mutant sources/results. The separate final protected regression passed **456/456**, zero failed/skipped/not run (`2957B9A3-CC51-4FA5-B17D-02DC4C80C8C4`). Optional direct-draw omission and separate M5 admission-only mutation recipes were not additionally run; the executed review RED supplies the admission counterexample.

Build recovery: Xcode's old build database became malformed before the added controls compiled; those failures are infrastructure failures, not behavioral RED. The owner approved foreground Xcode access and a fresh Derived Data location. Only Xcode's per-user Project Settings were changed to `/Volumes/WDBlack4TB/.hermes/cache/scratch/ldupdf-t020-deriveddata`; all existing build data was preserved. Actual settings readback and BuildProject verified the change. To return later, select Default Location in the same per-user settings; do not treat the preserved old database as repaired. Result bundles and sources have been copied into repository evidence so scratch expiry does not destroy this acceptance.

Final normal product checks: after tests, a stale embedded test-resigned helper carried broad testing exceptions despite a normal incremental build. That mismatch is preserved in `final-normal-product-profile.json`, not accepted as normal-worker proof. Touching only the worker verifier's source mtime forced a native worker rebuild/re-embed without changing source bytes or settings. BuildProject `BuildProject-Log-20261113-014616.txt` passed; `post-refresh-normal-product-profile.json` shows identical standalone/embedded worker SHA-256 `83e8c6d33c276978692a1becc359368e749f201828525bb0ba36e55893c3cfc6`, only app-sandbox/get-task-allow worker entitlements, unsandboxed app, Hardened Runtime and strict-valid signatures. These remain Development Debug artifacts, not Release/notarization or a T020-specific XPC execution claim. All 86 pre-existing source fingerprints stayed unchanged.
