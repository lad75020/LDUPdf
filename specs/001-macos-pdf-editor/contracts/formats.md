**Propagated**: 2026-11-26 — T104 / FR-020 — Owner defers correcting staggered ruled-table row order when native extraction already passes. Keep the existing verified ruled-table fallback and its disclosure, proved accented/formula CSV, and fail-closed behavior. The earlier T104 qpdf investigation is superseded; no new decoder, broader filter parity gate, or relaxation of resource limits, selected-file authority, cancellation, or publication. Historical failures remain failures.

**Propagated**: 2026-11-26 — T104 / FR-020 — Owner authorizes bounded, read-only reuse of the existing in-worker qpdf library for selected PDF page content only. Use already-admitted bytes, with recovery disabled, bounded encoded and decoded work, and cancellation. Qualify the exact filtered PDF profiles before integration; do not assume Quartz parity or silently reduce compatibility. No new dependency, file authority, PDF rewriting, or change to fidelity review, publication, or task status.

**Propagated**: 2026-11-12 — Always-connected/network-enabled baseline approved; app downloads, updates and approved non-document online services are allowed. PDF content/derived data stays local, FR-042/SC-007 remains active, and offline/no-model-download tests are retired. Keep least-privilege PDF-worker restrictions; add networking only where an approved workflow needs it, not an unsolicited updater/cloud/broker.

# Format and Capability Contract

Active macOS 27+ local-only design. Capability registry reports the exact qualified provider/version, input subset and fidelity before work. Qualification is implementation work; current tested OOXML useful-subset results and limitations are recorded in Documentation/Qualification/E2-OOXML.md. This is not whole-format or release acceptance. Unsupported errors are safe failure, not delivery of a required format.

## Required export families (FR-020)
| Family | Extension/profile | Local implementation and fidelity | Validation |
|---|---|---|---|
| Word | .docx | Custom OOXML writer: reconstructed editable paragraphs/runs, supported tables/images and page breaks; layout losses disclosed | ZIP/relationship/XML checks, text/style/table/image fixture inspection and independent opening |
| Excel | .xlsx | Custom OOXML writer: reconstructed table cells/sheets/types, not original formulas or workbook semantics | Cell values/types/order and package validation; ambiguity requires review |
| PowerPoint | .pptx | Custom OOXML writer: selected PDF pages to slides, supported editable text/image/shape placement; vectors may rasterize with disclosure | Slide count, text/geometry, independent opening; image-only slides cannot masquerade as editable reconstruction |
| CSV | .csv UTF-8 | Deterministic table reconstruction and RFC4180 serializer; per-table files, neutralize formula prefixes by default with disclosure | Parse round-trip, provenance and ambiguous-table review |
| RTF | .rtf | Native attributed-text serialization, not arbitrary page-perfect restoration | Unicode/styles/order and loss report |
| Text | .txt UTF-8 | Extracted text with explicit reading order/page separators; OCR only on request | Known tokens/order/Unicode |
| PNG | .png | Raster + ImageIO; selected pages, DPI/profile/alpha | Decode dimensions/profile/pixels |
| JPEG | .jpg | Raster + ImageIO; per-page quality/opaque background | Decode and loss tolerance |
| TIFF | .tiff | Multipage selected order or separate files | Frame count/order/bit depth |
| GIF | .gif | Static per-page indexed raster, disclosed palette loss | Decode/order/palette; not animation |
| XML | .xml schemaVersion=1 | Versioned document/pages/blocks/lines/spans text/quads/styles vocabulary | Schema, Unicode, finite coordinates; not arbitrary source XML restoration |
| HTML | .html + local assets | Custom static exporter of text/layout and local raster assets; no JS or remote dependencies | Offline rendering, text/order, safe URI and confined assets |

Twelve named families; PDF/A is excluded by owner, not an unsupported required family. Ordinary PDF Save/Save As is separate. Legacy DOC/XLS/PPT import/export and arbitrary modern Office feature parity are not promised.

## Creation/import directions (FR-019/021)
| Input | Local implementation | Required supported subset / constraints |
|---|---|---|
| PDF | PDFium/PDFKit revision pipeline | Protection policy; preserve supported properties and disclose/fail any unsupported loss |
| DOCX | Custom bounded OOXML reader + Core Text/Graphics | Paragraphs/runs/basic styles, tables and embedded images, explicit page layout; reject unrenderable content before output |
| XLSX | Custom OOXML reader + sheet-to-page layout | Selected sheets/ranges, cells/types/basic styles/merges and available cached formula results; no formula evaluator or hidden external refresh; missing cached value fails/discloses |
| PPTX | Custom OOXML reader + slide composition | Slide order/size, supported text/images/shapes/relationships; no animation/media/macros; unsupported charts/objects not silently dropped |
| PNG/JPEG/TIFF/GIF | ImageIO decode + PDF creation | Validate content signature, dimensions/frames/decompression caps; explicit frame order |
| RTF/TXT | Native text layout to PDF | Explicit encoding/fonts/page layout, local resources only |
| Static HTML | Bounded static subset parser + text/layout compositor | Text/basic blocks/local authorized images only; no browser JS/network, reject unsupported required styles/resources; no sibling traversal |
| Blank/clipboard | Explicit blank size or user paste text/image/PDF | No clipboard polling; unsupported paste errors |

CSV/XML are export-only. Multi-input create supports combined/separate outputs in chosen order. Every required OOXML direction needs representative fixtures and independent consumers; PDFium supplies none of these Office conversions. Adapters must be built and proven, not merely registered.

## Fidelity and safety
1. Detect content/type rather than suffix alone. Bind range/order to exact revision. Safe filenames and explicit collision policy; source aliases trigger confirmed replacement, never silent overwrite.
2. Settings include page IDs, DPI/color/background/quality and format options. Loss report names changed/removed page geometry, text/font/style, image, annotation/form/link/metadata properties before acceptance. Never call partial conversion complete.
3. OOXML ZIP/XML: bound entries, expanded bytes and ratios; reject path traversal/symlink outputs, external relationships/macros/DTD/entities; process embedded media within resource caps. Use a qualified pinned permissive ZIP library; no Office install, external converter or shell execution.
4. Test embedded/subset/missing fonts, RTL/CJK/ligatures, transparency, geometry, tables, links/annotations/forms. Custom layout cannot claim arbitrary Office fidelity; E2 failures block required capability/release or require an explicit approved scope revision.
5. Validators must be independent of producing adapter. Check package relationships and actual contents, not just extension/openability. Do not label a raster-only Office export editable.
6. Source permissions apply to extraction/conversion/batch too. No JS/actions/macros/automatic links or remote fonts. HTML sanitizes schemes/resources; CSV handles formula-leading values.
7. Registry distinguishes unsupported input, absent/unqualified provider, verification failure and language/runtime limitations; persist certification references, not identifying telemetry.
   The application OCR inventory includes only European Latin-script language tags returned by Vision whose text is exactly WinAnsi-representable in the OCR text layer (2026-11-26). Tags outside that product scope are never offered or admitted; those inside it must still be certified for the current runtime and mode before recognition.
8. No remote document-processing fallback; no runtime download of executable document-processing dependencies. Approved non-document assets/updates may use the network. User-selected print/browser handoffs are covered by local-only-boundary.md.

## Superseding owner direction — offline availability retired

Offline availability, clean first-run/no-cached-OCR-assets and zero-model-download qualification are not delivery requirements. Stop development work specific to proving them. This does not enable app-managed document uploads/cloud conversion/accounts/sync or weaken original/no-overwrite/descriptor/sandbox protections. System-managed asset acquisition may require connectivity; failure/unavailability must remain explicit and bounded. T019 retires only that offline-specific assertion; SC-007 document-privacy acceptance remains assigned to T091. Prior clean-VM approval is historical permission, not an active work requirement or a privacy PASS.
