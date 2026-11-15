**Current status: E2-OOXML = PASS for the tested T018 useful subsets (2026-11-12). T018 is checked.** Native Office **51/51**, current-source regressions **456/456**, actual source consumers **55/55**, actual candidate semantic checks **55/55 across explicit mixed reader profiles**. Original raw reader remains **54/55**; the literal-case limitation and supplemental profile are not hidden. No whole-format/UI/release acceptance is claimed.

See `Documentation/Evidence/Resume-T017-T019-20261112T150924Z/T018-ACCEPTANCE.md`, finalized native bundle/readback, current source hashes and `literal-profile-green51/qualification.json`. Final independent ownership and reader-profile reviews found no new blocker in their bounded scopes. T017/T019 remain open.

## Historical receipts below — superseded, not erased

**Status: E2-OOXML = FAIL (native parent execution, 2026-11-12): 33 passed / 4 failed / 0 skipped / 0 not run, 37 methods.** T018 remains unchecked. Actual independently consumed source/output captures pass for the tested subsets, but required table and Unicode positives still fail. Older source-only and 19/28 results below are historical.

> **Current continuation:** see `Documentation/Evidence/Resume-T017-T019-20261112T150924Z/STATUS.md` and `combined546-summary.txt`. Current native T017=9/3/8, T018=45/45, T019=24/25; all checkboxes remain pending review/required evidence. Sections below retain previous-run history.

**Generated-artifact caution:** the initial embedded Debug worker retained test-harness broad read-only/Mach exceptions. A post-review normal BuildProject now produces matching standalone/embedded worker binaries with sandbox/get-task-allow only, strict signatures and runtime flags. See current `final-integrity-check.json` and post-review codesign receipts; do not reuse historical mismatched profiles as current proof. Ordinary UI/release qualification was not rerun, and bundled analysis Markdown still needs exclusion before packaging.

## Current parallel implementation receipt — 2026-11-12

Integrated bounded typed PDF operator/text/style/media writers, PPTX masters/layout/order, Word ordered-flow handling and stronger independent media/color oracles. The useful-subset and hostile-input requirements were not reduced. New worker sources compile through the existing project; no project/signing/dependency changes or new publication/transport authority were authored.

Independent source review found real fill-color-reset, table-cell break-loss and JPEG PDF-declared-color defects. Tests were integrated before fixes and executed as genuine behavioral RED (0/7 in the combined new regression selection). After correction, native Word-cell refusal, color reset and JPEG profile/component regressions pass; the JPEG test changed from a measured 51-channel error to its unchanged <=3 bound. ZIP/XML/external-reference/hidden-text/clipping checks remain active. CGPDFStreamCopyData can allocate before post-copy bounds; no general hard decompression-memory guarantee is claimed.

Known RelativeColorimetric/Perceptual intents are now explicitly modeled, including q/Q state, raw component recomputation on intent change and per-image /Intent; unknown, Saturation and AbsoluteColorimetric intents still refuse in this subset. The paired intent admission/refusal test passes. Actual CoreGraphics PDF fixture metadata established that its ICC-based red is not necessarily raw sRGB FF0000. The vector oracle now independently renders the source PDF and compares it with serialized sRGB+alpha output (one 8-bit rounding unit maximum), retaining exact opacity and geometry checks; vector/transparency is GREEN. Image and soft-mask gates also pass with unchanged decoded pixel/alpha checks. No arbitrary color payload is ignored.

Four methods remain FAIL: required DOCX table export, required XLSX table export, literal SpreadsheetML export (upstream text extraction refuses before escaping is exercised), and required Unicode/RTL/CJK export. The Unicode method refuses first DOCX input; later family iterations are not assumed qualified. Captured table source emits real CoreText Tc=-0.0002; this remains outside the currently modeled tracking subset. Do not silently normalize it or drop the failure to obtain GREEN. Scoped diagnostic error wrappers were temporary only and restored exactly before final execution; diagnostic runs are not qualification receipts.

Final native receipt: `Documentation/Evidence/Parallel-T017-T019-20261111T234250Z/t018-final.xcresult`, 33/37. Final pinned consumers on exact captured bytes: **26/26 sources and 26/26 candidates PASS**, spanning all six directions, in `t018-final-consumers/summary.json`. This proves opening/content predicates of those actual cases, not every required subset or a full Office round trip. Earlier 13/15 candidate and 11/15 source failures are retained; source fixture MIME/dimension metadata and actual XLSX emitted used ranges were corrected, not the pinned verifier. The literal escaping code remains unqualified by its required positive despite source review.

Final separate pre-existing regression: 456/456, `regression456-final.xcresult`. No refused positive counts as success. No UI/release or E2/whole-feature acceptance. Source/workflow scope remains unchanged; all candidates use the admitted private stage and existing signed single-worker path.


# E2-OOXML — T018 source candidate, native qualification pending

Date: 2026-11-11. Active feature: `specs/001-macos-pdf-editor` (canonical `.specify/feature.json`; the lane mirror has no `.specify` directory). Contract: `contracts/formats.md`, FR-019/020/021, FR-006/008/036/041/042/043/044. T003/T004/T015 are recorded accepted prerequisites in the supplied baseline; their historical receipts do not qualify this candidate.

**Disposition: NOT RUN — parent native execution pending. T018 remains open.** No build, compilation, test, converter, consumer, app, or worker execution was performed in this lane. Twenty-eight XCTest methods are source-prepared, with no execution counts or output artifacts. Four required positive export gates are expected to remain RED with this candidate. A safe refusal is not acceptance of a required direction or useful subset.

Scope sanity: retain the approved unsandboxed selected-only host, sandboxed read-only-descriptor worker, one operation, private stages and app-only Save As new-copy/no-overwrite; add no broker, directory grant, backup, publication journal, replacement or crash recovery.

## Source candidate and boundary

`OOXMLQualificationTests.swift` calls the existing `DocumentWorkerClient.qualify` signed descriptor path. The shared proposal adds six conversion checkpoints plus four fixed selection probes, without a new XPC selector or production conversion command. Source stamps/hashes, process-wide lane reservation, source rehash, bounded stage write, cancellation, watchdog, rollback, close and peer/drain checks remain with that existing path. Office probes honestly report zero PDFium entries and no PDFium lifecycle claim; the new code uses native frameworks and ZIPFoundation. The profile is attached to the admitted `ClientTransfer`, so another rejected call cannot change it.

The new worker sources are DEBUG-only feasibility code. They accept bytes and return bytes, receive no final output URL, and never extract ZIP entries to filesystem paths. Only the existing receiver writes the operation's already admitted private stage. Tests create an exclusive stage in a new mode-0700 synthetic directory, open sources read-only, check exact source readback and candidate SHA-256/byte count, and check receiver close/drain. They do not exercise or requalify the host publisher. No comparator or T015 normalization is changed; Office reconstruction is not an equivalence-preserving PDF round trip.

The test's raw-value checkpoint lookup falls back to the current `.none` descriptor probe when the proposal is absent. The current real worker then returns a canary or a PDF-input refusal, which fails the conversion/package assertions behaviorally. This permits baseline RED without undefined symbols or a fake successful converter. Attach the existing pinned ZIPFoundation product to LDUPdfTests before that baseline run. Add worker sources and apply the shared proposal only for the candidate run. Preserve both native receipts.

## Deciding criteria

All methods below are on `OOXMLQualificationTests`. Every row has the same current disposition; the expected candidate behavior is a prediction from source, not a result. GREEN means the stated bounded assertion, never full E2 acceptance.

| Criterion / explicit pass condition | Exact deciding method | Current disposition | Candidate expectation |
|---|---|---|---|
| PDF→DOCX: source tokens in actual `w:p`/`w:tbl`, two table rows, page break, relationships resolve, no page images | `testPDFToDOCXContainsEditableParagraphsTablesAndPageBreaks` | **FAIL** (native, 2026-11-11) | GREEN for synthetic Latin text/table subset |
| PDF→XLSX: ordered A2/B3 cells, numeric 7, editable cells and no invented formulas | `testPDFToXLSXContainsOrderedTypedEditableCellsWithoutInventedFormulas` | **FAIL** (native, 2026-11-11) | GREEN |
| PDF→PPTX: two slides in source order, editable text shapes and finite positions | `testPDFToPPTXContainsEditableShapesAndOrderedSlides` | **FAIL** (native, 2026-11-11) | GREEN |
| DOCX→PDF: paragraph/table tokens, explicit two-page letter layout, bold font and actual embedded image | `testDOCXToPDFParagraphStylesTablesImagesAndExplicitLayout` | **PASS** (native, 2026-11-11) | GREEN |
| XLSX→PDF: cached 42, typed cell text, bold font, spanning A2:B2 border, no displayed formula source | `testXLSXToPDFCellsStylesMergesAndCachedFormulaValue` | **PASS** (native, 2026-11-11) | GREEN |
| PPTX→PDF: slide order, declared 720×540 size, text, real image XObject and visible standalone rectangle | `testPPTXToPDFSlideOrderSizeTextShapesAndImages` | **PASS** (native, 2026-11-11) | GREEN |
| Explicit selected PDF order 2→1 in each Office family | `testSelectedPDFPagesKeepExplicitOrderInAllThreeOfficeOutputs` | **FAIL** (native, 2026-11-11) | GREEN for fixed DEBUG selection probes |
| XLSX sheet 2, B2:C3 only, excludes other sheet and outside-range tokens | `testXLSXSelectedSheetAndCellRangeExcludesUnselectedContent` | **PASS** (native, 2026-11-11) | GREEN for fixed DEBUG selection probe |
| Missing formula cache: `fidelityRequiresReview`, no candidate, empty stage | `testMissingFormulaCacheRejectsWithTypedErrorAndNoOutput` | **PASS** (native, 2026-11-11) | GREEN |
| External workbook formula reference: `unsupportedContent` even with cache | `testFormulaExternalReferenceRejectsEvenWithCache` | **PASS** (native, 2026-11-11) | GREEN |
| Real deflate ratio bomb, per-entry expanded size, aggregate expanded size, entry count: `resourceLimit`, no output | `testZIPBombRatioExpandedEntryAggregateAndCountLimits` | **PASS** (native, 2026-11-11) | GREEN |
| Traversal, absolute/drive paths, backslashes, percent-encoded paths, duplicate names and symlinks: `unsupportedContent`, no output | `testTraversalAbsoluteEncodedBackslashDuplicateAndSymlinkEntriesReject` | **PASS** (native, 2026-11-11) | GREEN |
| DTD, file/remote XXE, billion-laughs declaration and UTF-16 entity input: `unsupportedContent`, no output | `testDTDXXEBillionLaughsAndUTF16EntitiesRejectWithoutOutput` | **PASS** (native, 2026-11-11) | GREEN |
| All three Office inputs reject external TargetMode, remote/file targets, OLE/ActiveX/macros without output | `testExternalRelationshipsRemoteTargetsOLEAndMacrosRejectAcrossFamilies` | **PASS** (native, 2026-11-11) | GREEN |
| Unsupported chart/object wrapper is refused rather than omitted | `testUnsupportedChartAndUnknownMarkupRejectBeforeOutput` | **PASS** (native, 2026-11-11) | GREEN |
| Truncated ZIP and dangling image relationship: `unsupportedContent`, no output | `testMalformedArchiveAndMissingRelationshipTargetRejectWithoutOutput` | **PASS** (native, 2026-11-11) | GREEN |
| Interleaved Word break/multiple cell paragraphs need review; inherited slide layout is refused | `testUnimplementedWordInlineFlowAndInheritedSlideContentRefuseLoss` | **FAIL** (native, 2026-11-11) | GREEN |
| Unsupported spreadsheet font or nonblack color needs review, no output | `testUnsupportedSpreadsheetFontAndColorRefuseInsteadOfChangingAppearance` | **PASS** (native, 2026-11-11) | GREEN |
| Unknown attributes/namespace spoofing, duplicate singleton containers and direct structural text refuse; overdeep XML hits `resourceLimit` | `testUnknownAttributesNamespaceSpoofingAndDeepXMLRejectWithoutOutput` | **PASS** (native, 2026-11-11) | GREEN |
| Relationship namespace alias works; numeric slide `id` is distinct from relationship `r:id` | `testAlternateRelationshipPrefixDoesNotConflateNumericSlideID` | **PASS** (native, 2026-11-11) | GREEN |
| Valid PNG dimension 4097×1 is refused before full image decode | `testEmbeddedImageDimensionsAreBoundedBeforeDecoding` | **PASS** (native, 2026-11-11) | GREEN |
| Inconsistent table columns need review, no output in all Office directions | `testAmbiguousPDFTableColumnsRequireReviewAndNoOutput` | **PASS** (native, 2026-11-11) | GREEN |
| Main OPC part and MIME type must match direction, independent of source filename | `testContentTypeAndMainPartMustMatchDirection` | **PASS** (native, 2026-11-11) | GREEN |
| Already-cancelled work does not dispatch or write a stage and leaves clean client ownership | `testCancellationBeforeWorkerTransferLeavesNoStage` | **PASS** (native, 2026-11-11) | GREEN, including baseline |
| Required image-bearing PDF export actually preserves images in DOCX/PPTX packages | `testRequiredPDFImageExportGateForDOCXAndPPTX` | **FAIL** (native, 2026-11-11) | **RED**: graphics are refused; no image extraction/export exists |
| Required PDF bold styling appears as Word run properties | `testRequiredPDFBasicStyleExportGate` | **FAIL** (native, 2026-11-11) | **RED**: text export does not preserve font/style runs |
| Required Unicode/RTL/CJK content survives all three exports | `testRequiredPDFUnicodeRTLAndCJKExportGate` | **FAIL** (native, 2026-11-11) | **RED**: exporter refuses outside bounded Latin subset |
| Required PDF vector/transparency content produces real PPTX shape or raster resource, with losses requiring disclosure before acceptance | `testRequiredPDFVectorAndTransparencyExportGate` | **FAIL** (native, 2026-11-11) | **RED**: graphics/transparency extraction is absent |

Baseline expectation: the 27 methods other than pre-transfer cancellation should be behavioral RED against the current canonical worker; cancellation should already be GREEN. Candidate expectation: 24 bounded GREEN methods, four required-positive RED methods. These are method counts, not expanded fixture-case counts. Any compile failure is an integration blocker, not a RED behavioral receipt.

## What is prototyped, and what remains unqualified

- DOCX import composes fixed page size/margins, runs with black basic font/size/bold/italic, rectangular grid tables with horizontal spans, separate inline PNG/JPEG paragraphs and leading page breaks. Arbitrary paragraph properties, interleaved text/images/breaks, nested/multi-paragraph cells, fields, headers and inherited styles are refused. The three permitted font names are a prototype mapping to Helvetica variants, not an established font-fidelity guarantee.
- XLSX import composes visible sheets, plain/shared strings, numbers/booleans, black general-format basic font styles, bounded merges and cached formula results. It never evaluates formulas or refreshes links. Missing caches fail; unsupported number formats/objects/styles fail. The selected-sheet/range seam fixes sheet ordinal 1 (zero-based) and B2:C3 for qualification; it is not the eventual generic, revision-bound command model. Partial merged selections require review.
- PPTX import composes explicit slide sizes/order, zero-inset positioned text, separate PNG/JPEG pictures and rectangular outline shapes. Themes, layouts/masters, groups, animation/media/charts/OLE/macros, unsupported fills/rotations and unknown markup are refused. This is narrower than the required full useful subset; no parity claim is made.
- PDF export inspects immutable text/character geometry; aligned large gaps reconstruct rows/cells. A single or inconsistent multicolumn row needs review. DOCX gets real paragraphs/tables; XLSX gets real cells (canonical numeric spelling only, other values retained as strings); PPTX gets text boxes. Original formulas are never inferred. Image/vector/hidden text/clipping and selected catalog properties are refused. Font, geometry, reading-order and ligature fidelity beyond these synthetic cases remain unqualified.
- No production registry, loss/consent UI, generic PageID/range transport or host publication is delivered. The fixed selection probes do not qualify those later T054/T055/T057–T059 contracts. No required capability may be enabled from this record. Missing fonts, mixed geometry, preserved links/forms/metadata and broader real-layout cases still need representative fixtures and independent checks before E2 can pass; existing refusal code is not full hostile-PDF qualification.

Static limits in the candidate: 16 MiB input; 128 ZIP entries; 2 MiB per expanded entry; 8 MiB total expanded bytes; ratio ≤100; compressed size bounded by input before arithmetic; extraction counts/CRC checked. XML is UTF-8 only, ≤512 KiB, depth <48, ≤20,000 elements, ≤32 attributes/element and bounded text. DTD/entities are rejected before parsing, external resolution is disabled, namespaces/attributes/child contexts and relationships are checked. PNG/JPEG are ≤2 MiB, one frame, ≤4096 per dimension and ≤16 million pixels before decode. PDF export is ≤64 pages; final imported PDF rendering is ≤128 pages; sheets are ≤32, ≤1000 rows and ≤8 columns with bounded pagination. These are source constants, not measured memory/time certification.

## Independent consumers — required parent execution

The producing adapter is not used by the native assertions. Export tests reopen ZIP bytes and use Foundation `XMLDocument`/XPath for editable content, types, slide geometry, package targets and absence of invented formulas. Import tests use CoreGraphics geometry/rendering/image inventory plus PDFKit text/font inspection against the Core Text/Graphics compositor. XML well-formedness/XPath is **not** full OOXML schema conformance, independent Office opening or arbitrary-layout proof.

The six positive methods above must additionally have their actual outputs checked by the existing T004 tools in canonical `Tests/Tools`. Current pinned consumers read from `requirements.txt` are python-docx 1.2.0, openpyxl 3.1.5, python-pptx 1.0.2, pikepdf 10.18.0 and Poppler 26.10.0. The lockfile is authoritative for parent execution; do not install/download anything from this lane.

For a parent native run only, opt in with `LDUPDF_T018_RETAIN_FIXTURES=1` in the test environment. Each structurally checked positive candidate prints `T018_CAPTURE` with its direction, actual hash and a newly created private synthetic fixture root. It retains `candidate.docx`/`.xlsx`/`.pptx`/`.pdf` and `expected.json`; default runs close and remove only their own directory. No capture or output exists from this source-only lane. Retained fixtures are synthetic and the parent owns their cleanup.

Parent-run example, substituting an actual captured root and its actual extension (do not execute in a lane):

```sh
/Volumes/WDBlack4TB/Code/LDUPdf/.hermes/qa-tools/bin/python \
  /Volumes/WDBlack4TB/Code/LDUPdf/Tests/Tools/verify-output.py \
  --input "$T018_CAPTURE_ROOT/candidate.docx" \
  --expected "$T018_CAPTURE_ROOT/expected.json" \
  --report "$T018_CAPTURE_ROOT/independent-report.json"
```

Repeat for all six directions and independently open/inspect the synthetic Office **inputs** as well; the source is named `selected` inside the captured directory and can be copied under a correct extension within that same test-owned directory for T004. Supply input expectations from the fixture, not PDF-output cache expectations: T004's XLSX Office consumer reads formula source, while this import prototype renders the separately asserted cached result. Retain input/output hashes, native result bundle, exact consumer reports and rendered evidence. Do not use the corpus-only Swift wrapper for arbitrary captured paths; its root restrictions intentionally reject those paths. Consumer missing/unavailable/rejected is not a skip or PASS. No T004 consumer was invoked here.

## Exit rule

Every row above is **NOT RUN — parent native execution pending**. Independent-consumer evidence for the six named positive methods is also **NOT RUN — parent native execution pending**. Fix any native compile/API/behavior failure without weakening these criteria. Preserve the four required-positive RED gates and the rejection pairs until their behavior is implemented and independently proven, or obtain an explicit owner-approved scope revision. Do not check T018, enable Office providers or begin dependent work from this candidate.


## Native results (parent, 2026-11-11)

Scope gate: OOXML qualification tests and a DEBUG worker prototype only, output to the private stage only; no file-handling machinery added.

Integration: the owner linked the already-pinned ZIPFoundation product to `LDUPdfTests` in Xcode (Target Dependencies and Link Binary With Libraries); no other project setting changed. Test file added to `LDUPdfTests`; four files added under `LDUPdfDocumentWorker/OOXMLPrototype/`. The three-file shared DEBUG diff applied cleanly. One compile fix was needed in `OOXMLExport.swift` (`CGPDFContentStreamCreateWithPage` and `CGPDFScannerCreate` return non-optional handles; the optional bindings were removed and matching release calls added).

| Run | Result | Evidence (`Documentation/Evidence/Resume20/`) |
|---|---|---|
| Test file only, worker unchanged | 1 / 28 (27 behavioural failures, as predicted) | `t018-first-run-red.xcresult` |
| Candidate prototype + shared diff | 19 / 28 | `t018-candidate-run.xcresult`, `t018-candidate-BECCB1E3.txt` |
| Existing 16 suites with all lanes integrated | 456 / 456 | `all-lanes-regression456.xcresult` |

Passing (19): DOCX to PDF, XLSX to PDF (including the cached-formula rule and selected sheet/range), PPTX to PDF; rejection of ZIP bombs, traversal/absolute/symlink/duplicate entries, DTD/XXE/entity expansion, external relationships/remote targets/OLE/macros, unsupported chart and unknown markup, malformed archives, unknown attributes and namespace spoofing, oversized embedded images, mismatched content type; missing formula cache; ambiguous PDF table columns requiring review; cancellation before transfer.

Failing (9):
- PDF to DOCX and PDF to XLSX: refused with `fidelityRequiresReview`, so no output. Not diagnosed; the prototype's conservative graphics-operator refusal is the first suspect.
- PDF to PPTX: output produced but the editable-shape and slide-order assertions fail.
- Selected PDF pages in explicit order across the three Office outputs: fails.
- The four required export gates (images, basic styles, Unicode/RTL/CJK, vector/transparency): fail, as the lane predicted.
- `testUnimplementedWordInlineFlowAndInheritedSlideContentRefuseLoss`: the DOCX case is refused with `unsupportedContent` where the test requires `fidelityRequiresReview` (it is still refused, with a different error code).

The lane predicted 24 passes; the PDF-to-Office directions did worse than predicted.

Not done: the independent consumer check with the pinned T004 toolchain on real outputs (structural XML checks in the tests are not an opening/conformance receipt), independent review by the parent, UI tests, Release build. No criterion was changed.
