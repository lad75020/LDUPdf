# T002 native bootstrap evidence

## Scope and layout

One canonical project: `Native/LDUPdf/LDUPdf.xcodeproj` inside the existing repository. Created with XcodeNewProject in its final location; worker added with XcodeNewTarget (`com.apple.dt.unit.osxxpcservice`). This is a bootstrap status window, not a PDF reader/editor. No PDF workflow is accepted or exposed.

Source/test paths proposed in tasks.md are mapped under `Native/LDUPdf/`; repository-level specs/Tests/Dependencies/Documentation retain root locations. Generated entry files currently use template names `LDUPdf/LDUPdfApp.swift` and `LDUPdfDocumentWorker/main.swift`; feature-organized entry-point refactoring is deferred until the relevant implementation begins. No NSDocument, source opening, source write or source autosave exists in this bootstrap.

All project/target changes were made through Xcode tools. No project internals were read or text-edited. All builds and native test executions used BuildProject, RunSomeTests and RunAllTests; no shell xcodebuild or swift build/test was run.

## Observed native verification

Workspace handle `workspace-ycse8Wp0Ov`, shared active scheme `LDUPdf`, My Mac.

- BuildProject(buildForTesting=true): PASS, 3.463 s, no errors. Log `BuildProject-Log-20261111-013449.txt`.
- Meaningful RED: RunSomeTests selected `LDUPdfUITests/testQualificationStatusIsHonest()` before the status screen existed: 1 executed / 1 failed, 0 not-run. Failure was absent qualification title, not a compiler/infrastructure failure.
- GREEN: RunAllTests after adding the status screen: 2 executed / 2 passed / 0 failed / 0 skipped / 0 not-run.
  - `LDUPdfUITests/testQualificationStatusIsHonest()` launches the app, reads its honest qualification status, asserts no Edit PDF/Apply Redactions buttons, and terminates its own app.
  - `LDUPdfTests/buildHostMatchesDeclaredPlatform()` checks native arm64 macOS 27+ runtime.
- Green xcresult: `/var/folders/gq/fj68kcfn2t1fb21qqrt6b44h0000gn/T/ActionArtifacts/default/RunAllTests/Test-LDUPdf-2026.11.11_01-36-42-+0100.xcresult` (retained copy under Documentation/Evidence).
- Read-only independent settings snapshot (`deleg_8c469b8e`, XcodeListTargets/XcodeListSchemes/GetTargetBuildSettings): all four targets evaluate macOS 27.0, arm64, Swift 6.0, complete strict concurrency, macosx only. App and worker evaluate sandbox YES, incoming/outgoing network NO. This is evaluated Debug configuration, not signed-entitlement verification or Release acceptance.
- Exactly four targets: LDUPdf application, LDUPdfDocumentWorker XPC service, LDUPdfTests unit bundle, LDUPdfUITests UI bundle. One shared LDUPdf scheme. Build/test include the helper dependency. Embedded signing and an actual XPC message must still be qualified in E1.

## Initial failed attempt (not accepted)

XcodeNewProject refused an existing product directory by contract, so the first template was generated in task scratch then moved into the repository. The template retained absolute source paths. BuildProject at that location failed: missing `LDUPdf.debug.dylib`; XcodeLS omitted the missing source groups. Close/reopen did not repair them; XcodeMakeDir reported no valid insertion actions. A trial group rename was reverted. A trial UI project-format conversion was confined to this abandoned scaffold; no result from it is accepted. The failed scaffold is not canonical and is quarantined separately for diagnostics. The successful project was recreated directly at its final repository location; it has not been relocated.

**T002 result: bootstrap PASS only.** E1/E2, signed helper isolation, permissions, PDF capabilities, offline privacy, performance, usability, release/archive/notarization all remain NOT RUN. No feature acceptance or distribution-readiness claim follows from two bootstrap tests.
