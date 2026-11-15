# Third-party notice inventory — T005 static acceptance

**T005 static inspection is accepted; PDFium and ZIPFoundation are now integrated into the worker only, and the bounded T006/E1 development profile passes.** See `Documentation/Qualification/{T005,E1}.md` and the dependency lock for the exact evidence/trust boundary. Distribution notice packaging and release acceptance remain pending.

- Wrapper: espresso3389/pdfium-xcframework, exact source commit `e3b3cbd227d6b76b9a59ef60617a531b183ccaea`. MIT text retained as `Dependencies/Notices/PDFium-wrapper-LICENSE`.
- PDFium: non-V8 macOS arm64 artifact from bblanchon/pdfium-binaries `chromium/8125`, SHA-256 `4939bd935ac83ddc09a3a4f038bc43a19cea1660316a3667f26cb07a070e139d`. Root LICENSE and all 18 files in that artifact's licenses directory are retained under `Dependencies/Notices/PDFium/`. They cover PDFium and bundled components; the wrapper MIT license alone is insufficient. The wrapper XCFramework ZIP has no notice/license entries.
- ZIPFoundation 0.9.20: annotated tag resolves to commit `22787ffb59de99e5dc1fbfe80b19c97a904ad48d`. MIT text retained as `Dependencies/Notices/ZIPFoundation-LICENSE`. The pinned manifest selects Apple's system Compression framework on macOS; the non-Apple CZLib branch is not a new app runtime dependency.

The 21 retained files and their actual hashes are enumerated in the original `Documentation/Evidence/T005/notice-inventory.json`. All were rechecked in `resume12-static-audit.json`. Preserve exact applicable notices in final distribution once integration is qualified.

The v158 tag versus 144 wrapper-metadata mismatch is retained and explained, not relabeled. Pinned precompiled release provenance is accepted for T005; source-to-binary reproducible-build attestation is unavailable and is not claimed. Actual worker package resolution/import, strict-concurrency isolation and the bounded signed-helper runtime profile passed T006; distribution packaging/release and all later feature gates remain pending.

Development-only corpus/forensic/OOXML tools and their notices are separately owned under T003/T004. They are not app runtime dependencies and must not be bundled merely because they exist in the repository. See their own receipts for qualification; this notice inventory alone certifies no feature output.
