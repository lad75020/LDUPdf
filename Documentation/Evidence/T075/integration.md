# T075 — canonical integration

T075 is the tests-first milestone, not implementation of the security workflows. Ported the two test files and the T075 checklist disposition from `feat/t075-security` (`ab4cfaa` plus the isolated test edits) onto canonical `master` at `c51db18`. Unrelated worktree changes were not imported. T074's owner-approved closure already existed in the canonical working tree and was preserved separately.

`BuildProject` for testing succeeded. The canonical focused hosted run matched the isolated result: 9 controls passed (authorization, redaction forensic checks, stale review and verifier refusal) and 4 tests intentionally failed at production command decoding (`Protect.run` apply and remove, `Redact.apply`, `Sanitize.run`), with no skips or not-run cases. Nested consent and execution assertions behind admission did not run. Canonical result: `canonical-hosted-red.xcresult`; isolated hosted and three native UI entry-point failure receipts are archived in `isolated/`. The native UI tests were discovered on canonical but not rerun there; the isolated runs reached the reader, then stopped at the missing controls. At T075 closure, T076–T081 and full Q7 qualification were open. T076 subsequently closed for value contracts and dispatch refusal only; see [T076 closure](../T076/closure.md). T077–T081 and full Q7 qualification remain open.

Ported test SHA-256:

- `SecurityTests.swift`: `54658b462fd5e7f2bca09f8aaa042b7dd031872f895fd7f827f8103df57d90c3`
- `SecurityWorkflowTests.swift`: `7c4c2b1239f36d4832fd54e59ace657753214625eeb53427cef6902a8e3222cb`

Raw Xcode result bundles and their JSON exports are retained locally, not tracked in Git.
