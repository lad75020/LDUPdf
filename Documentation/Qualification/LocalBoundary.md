# T022 — Local boundary and private temporary storage

Status: **accepted as a bounded policy/cleanup component**, not whole-app document-privacy, UI, FoundationExit or release acceptance.

## Scope and implementation

T022 depends only on T015 and was explicitly authorized in parallel with T021. Source ownership was disjoint. Open/Edit + Save As a new copy remains unchanged: no source replacement, backup, grant broker, publication journal or custom crash recovery was introduced.

- `Native/LDUPdf/LDUPdf/Application/LocalBoundaryPolicy.swift`: explicit user activation/disclosure required for the exact unchanged HTTP(S) target; no relative/credential/control/active-content targets; no JS/Launch/automatic attachment/remote-resource action. Document-transmission categories are refused, while payload-free non-document-service eligibility remains permitted. Actual system adapter uses NSWorkspace. Refusals retain only operation UUID and closed error code.
- `Native/LDUPdf/LDUPdf/Infrastructure/Persistence/PrivateWorkspace.swift`: actor-owned fresh flat temporary directory, fixed exclusive artifact slots, descriptor-relative no-follow access, private modes/UID/ACL checks, bounded bytes, identity/namespace preflight, explicit terminal cleanup and checked native-resource ownership. It cannot adopt session revisions, source files or publisher stages. Cancellation does not bypass required cleanup, and uncertain removal is reported honestly.
- `Native/LDUPdf/LDUPdfTests/Integration/LocalBoundaryTests.swift`: real owned filesystem controls, original/unselected byte+identity preservation, explicit browser policy, redacted diagnostics and normal signed-product inspection. No unrelated user files or websites are fixtures.

## Executed qualification

All native builds and tests used the canonical Xcode scheme through BuildProject/RunSomeTests, with normal signing and strict language settings.

| Selection | Passed | Failed | Skipped | Not run |
|---|---:|---:|---:|---:|
| Initial behavioral RED (throwing source) | 2 | 47 | 0 | 0 |
| Initial candidate | 44 | 7 | 0 | 0 |
| Expanded behavior plus entitlement predicate GREEN | 51 | 0 | 0 | 0 |
| Separate normal-product class, including predicate | 4 | 0 | 0 | 0 |
| Final complete new selection (unique methods) | 54 | 0 | 0 | 0 |
| Protected pre-existing regression plus T020 verifier | 524 | 0 | 0 | 0 |

The seven candidate failures exposed an invalid directory-link-count postcondition: a held APFS directory retains its link count after successful rmdir. Bounded owned native probes confirmed this; production now checks successful removal, retained directory identity and exact parent/name ENOENT. Regular-file unlink still checks its actual zero link count. No assertion or original-file protection was relaxed. An SDK type conversion was required for ACL_FIRST_ENTRY.

Independent oracle review found an incomplete worker-entitlement denylist and a missing write-after-namespace-substitution control. New controls were executed RED before GREEN; the normal product now passes a closed reviewed worker profile predicate, and the substituted-directory write control preserves both namespaces. Independent production review reported **no substantiated High/Medium finding** within the bounded threat model; exact reviewed production hashes match the final source.

Normal BuildProject initially left an embedded test-resigned helper with broad testing exceptions; that result is preserved as failed profile evidence. A subsequent normal worker rebuild/re-embed produced matching standalone/embedded worker executables with only app-sandbox/get-task-allow, an unsandboxed host, Hardened Runtime and strict-valid signatures. A hash-bound snapshot of that actual normal Development Debug app was inspected by the native product tests; it is not a test-host entitlement claim. The test runner offers no environment override, so tests consume the parent-created frozen product reference with executable-hash readback.

The actual SystemBrowserHandoff returned **OS acceptance true** for the non-document `https://example.com/` target in RunCodeSnippet. A subsequent browser-tab comparison did not observe that URL. No website navigation or delivery is claimed; see the separate smoke receipt. Policy tests independently establish activation/disclosure, no forbidden browser dispatch and exact target preservation. User-facing disclosure UI is not delivered by this task.

Receipts, complete native result bundles, frozen candidate, source hashes, normal-product checks and independent review: `Documentation/Evidence/T022/`. Final native summary: `867CC820-D6CA-4BCA-97A9-A73BA36E9AC3`; machine-readable scope: `status.json`. Regression summary: `F56431AE-E935-4CB3-8B3D-8048F4A413BE`; its full archived bundle is in `Documentation/Evidence/T021/`.

## Limits and successor ownership

- Future callers must route document/network/browser actions through the policy and await temporary-workspace cleanup on every terminal exit. The current component tests are not proof that later UI/services are wired.
- T091 retains process/interface-attributed document-egress and SC-007 acceptance. No blanket offline/zero-network requirement was restored; approved non-document services remain allowed. Unchanged worker tests in the protected regression demonstrate actual socket denial and active-content refusal separately from policy classification.
- No universal resistance to simultaneous hostile same-UID namespace races, secure media erasure, filesystem snapshots, power-loss durability or native peak-RSS guarantee is claimed.
- T023/FoundationExit, full UI journeys, Developer ID/notarization, minimum-platform/hardware matrix and release remain open. T016/T017 known exceptions are unchanged.
