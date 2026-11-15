**Propagated**: 2026-11-12 — Always-connected/network-enabled baseline approved; app downloads, updates and approved non-document online services are allowed. PDF content/derived data stays local, FR-042/SC-007 remains active, and offline/no-model-download tests are retired. Keep least-privilege PDF-worker restrictions; add networking only where an approved workflow needs it, not an unsolicited updater/cloud/broker.

# Local Document Processing and Network Boundary Contract

Owner decision removes US9 and FR-038–040 entirely; IDs remain retired, not deferred. PDF/A conversion/conformance is also outside scope. This negative contract replaces the former cloud API draft, which must not guide implementation.

## Product and build boundary
- No account/login, cloud repository, sync queue, upload endpoint, public share token/link, QR share, email compose/share feature, backend or storage-provider integration.
- The app is network-enabled and connectivity is assumed available. Approved non-document downloads, updates, assets and online services are permitted; use authenticated HTTPS where appropriate, bound/cancel transfers, verify executable/resource provenance and applicable licenses, and disclose capability/asset failures. Do not add an unsolicited updater or remote service merely because networking is allowed.
- PDF processing and contents stay local: no remote OCR/conversion or document/derived-content upload fallback. No cloud storage/accounts/sync/sharing or default telemetry is added by this decision. Keep PDF parsing in the least-privilege sandboxed worker; network entitlements belong only to a component implementing an approved network workflow, not automatically to the parser.
- Documents, extraction, annotations, filenames, thumbnails, OCR, temporary copies and journals remain on device under selected-file and private-container authority. Logging excludes identifying content and full paths by default.
- Saving into a user-selected directory independently synchronized by the OS does not implement app sync; LDUPdf neither enumerates nor manages remote copies. Export a normal file; use other software independently if desired.

## Explicit platform handoffs
- A user may click a PDF http/https link and explicitly open the system browser after disclosure. Never append PDF contents, filenames, local paths or app secrets to a URL; unsafe launch/file/JavaScript schemes are denied. The browser controls subsequent network traffic.
- Native printing may use the user's system-configured network printer. Preview and explicit print consent authorize only the selected pages/job. No silent printer selection or app-managed network upload. Spool acceptance is not physical delivery; cancellation may not retract spooled pages.
- The separate network-enabled baseline permits approved non-document services; browser/print handoffs do not authorize document uploads or new cloud features. Attribute allowed services and external handoffs separately from forbidden document/identifying-data transmission.

## Acceptance and forbidden fallback
Qualify workflows with the declared network/asset prerequisites, not a blanket offline/network-denied guarantee. Verify app/helper entitlements, dependency options and document-privacy egress evidence across relevant processes/interfaces; distinguish permitted update/asset/service requests from forbidden document-content or document-identifying metadata uploads. Do not infer complete privacy from a capture missing processes/interfaces. Missing capability remains an actionable bounded failure; it never silently sends a document to a remote processor.

## Bounded T017/T019 qualification authority — owner approved 2026-11-12

Existing selection/command/descriptor/file authority is unchanged. A local, audited worker-only structural capability may detach existing selected field graph entries and reuse exact appearances/resources after independent dependency qualification; it may not enable deferred new-field/reply authoring. A clean local macOS VM and required tool/OS downloads are development-only; network isolation stays within that owned guest. No host-network disruption or host OCR-asset deletion is authorized. ~~Real first-run process/asset/egress evidence remains required~~ offline-only portion retired by the later owner direction; SC-007 document-privacy evidence remains required. Approval is not a PASS receipt. T017/T019 stay unchecked until their active gates pass; T018 acceptance is preserved.

## Superseding owner direction — offline availability retired

Offline availability, clean first-run/no-cached-OCR-assets and zero-model-download qualification are not delivery requirements. Stop development work specific to proving them. This does not enable app-managed document uploads/cloud conversion/accounts/sync or weaken original/no-overwrite/descriptor/sandbox protections. System-managed asset acquisition may require connectivity; failure/unavailability must remain explicit and bounded. T019 retires only that offline-specific assertion; SC-007 document-privacy acceptance remains assigned to T091. Prior clean-VM approval is historical permission, not an active work requirement or a privacy PASS.
