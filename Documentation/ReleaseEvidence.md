# LDUPdf implementation evidence

## T001 — Host/toolchain baseline (2026-11-11T00:20:17Z)

Observed by Hermes using local commands, not inferred from planning metadata.

- Repository: `/Volumes/WDBlack4TB/Code/LDUPdf`
- Git HEAD: `00009996f5c72bad6d7ff705cc08a69d11fee771`; branch `master` (unchanged).
- Pre-existing dirty paths: modified `.specify/memory/constitution.md`; untracked `specs/`, `LDUPdf-planning.zip`, `LDUPdf-tasks.zip`. Preserve them; no automatic commit or branch switch.
- Host: macOS 27.2.1, build 26B131, native arm64.
- Hardware: Mac Studio Mac16,9, Apple M4 Max, 36 GB RAM. This is one observed development host, not a minimum-supported-hardware certification.
- Active developer directory: `/Volumes/WDBlack4TB/Applications/Developer/Xcode.app/Contents/Developer`.
- Xcode 27.2, build 27B52; macOS SDK 27.2.
- `xcrun swift --version`: Apple Swift 6.4.2 (`swiftlang-6.4.2.1.9 clang-2100.4.1.1`), target arm64-apple-macosx27.2.0. Required Swift 6.4 compiler family is available; target language mode must still be configured to Swift 6.0.
- No additional toolchains found under `/Library/Developer/Toolchains` or `~/Library/Developer/Toolchains`.
- Spec Kit prerequisites resolved the active feature directory and required tasks successfully.
- Read-only checklist gate: requirements.md 16/16 checked, zero unchecked.
- extensions.yml has no before_implement or after_implement hooks.

**T001 result: PASS.** No app build, test, sandbox/XPC qualification, signing identity authorization, PDFium capability, release hardware matrix, or distribution result is implied.
