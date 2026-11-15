# E2-redaction — T021 bounded prototype qualification

Status: **PASS — bounded T021 prototype accepted. T021 is checked; shipped UI/FoundationExit/release remain unqualified.**

## Scope and implementation

Existing one sandboxed worker/native lane, FoundationStageJob/client/coordinator/watchdog/descriptor owners and parent-only OutputPublisher are retained. Ordinary Open/Edit → Save As a NEW COPY remains; no broker/grants, overwrite, backup, journal, automatic replay, custom recovery, remote processing or new UI was added. T020 remains a separate verifier prerequisite. T022 is independently complete; T016/T017 exceptions unchanged.

Every source page is rendered sequentially; top-left displayed-crop rectangles project outward with floor/ceil, expand explicit pixel margins and clip only margins. Destructive RGBA overwrite precedes snapshots/PNG/PDF encoding. Fresh output contains only catalog, flat page tree and one new raw RGB image/content/page triple per page: no source objects/fonts/text/OCR/forms/links/annotations/attachments/layers/metadata/thumbnails/history. Prepare returns a complete sanitized review and full loss disclosure. Apply requires exact independent operation/revision/source hash/page order/settings/regions and consent, rehashes/rerenders and compares the full review, then calls the unchanged packaged RuntimeOutputVerifier. Only verified bytes can construct Candidate.

Typed DEBUG signed prepare/apply uses the existing job on ORIGINAL descriptor bytes, edit AND copy authorization, crypto/signature refusals, source rereads, stage/fsync and checked cleanup. The existing host coordinator checks exact review/consent/receipt/current revision and ACTUAL FD readback. App-only host checks independently recognize the exact generated PDF/PNG profile, original geometry, derived masks, decoded pixel hashes and full byte/xref/EOF accounting. Ordinary preservation comparison remains strict outside the explicit typed redaction branch. Publication uses the existing parent new-copy publisher.

## Supported profile / limits

Source is the conservative unfiltered classic-xref/direct-stream-length prototype: <=16 MiB, 8 pages, 256 regions, integral finite contained media/crop extents <=1440 points, UserUnit1 and quarter turns. Filter/DecodeParms/F/FFilter/FDecodeParms, inline images, xref/object streams, encryption/signatures/certification and unqualified visible appearances refuse. No native repair or quality fallback. DPI72/144; opaque DeviceRGB8; explicit background/fill; margin1...16 pixels; <=1M pixels/page, <=2M total plus T020 limits. Signed seam lowers PDF to1MiB and per-page/total PNG to384KiB, retaining complete1MiB JSON/base64 wire ceiling and pre-render size refusal. One owned page buffer at a time; existing12s watchdogs remain. Native internal cache/RSS is not certified.

## Native RED → GREEN

All native runs used canonical BuildProject/RunSomeTests. Compiler, fixture and stale-product failures were recorded separately, not called behavioral RED. Full summary/console and finalized original Xcode result bundles are in Documentation/Evidence/T021/.

| Selection | Passed | Failed | Skipped | Not run | Summary ID |
|---|---:|---:|---:|---:|---|
| Initial fixture controls |3|0|0|0|5CD6A2B6-B8E1-46C7-A5ED-7D5187DF3F80|
| Initial leaf RED |3|71|0|0|B4612D84-9AE2-4F8B-A4F0-EE1159389947|
| Source-decoder review RED |1|2|0|0|970B6573-B506-406B-A0B4-0A083B1F1E3E|
| Expanded leaf GREEN |82|0|0|0|67ECFA20-05E3-4040-B925-77DF415AD35E|
| Signed integration RED |18|60|0|0|28A9E531-809E-42DE-ADB7-F400E418B237|
| Signed integration GREEN |78|0|0|0|19FDE729-8586-4371-9103-5B37EDB115C7|
| Signed publication/capture |1|0|0|0|B3C8317B-8901-45DA-8D9B-6FBA2ED8888A|
| Combined selected regression |738|0|0|0|B5797C5D-E8EF-42E6-B891-18C719F1B2BB|

Combined selection:524 protected/T020 results +82 leaf/capture +78 signed +54 T022, including parameterized results counted from full summary. Excludes T016–T019 qualification and UI suites; not whole-scheme/corpus acceptance. Tests exercise all-page/outside-mask/unmarked pixels, literal margins, 144DPI and rotated crops, exact binding/consent/PNG/mask tampering, actual verifier mutations, authenticated signed PID/drain, actual stage/source/receipt/geometry/pixel forgery, stale revisions, refusal/cancellation before publication, actual write rollback/watchdog death/explicit no-replay recovery, real new-copy publication and collision/original preservation.

## External forensic execution on exact signed publication

Capture source/published bytes, review, explicit harness consent and authenticated process observation before fixture teardown: Documentation/Evidence/T021/signed-captures/92149924-D79C-4D16-84E5-E656640324AC/. Output was never re-saved by another writer.

- Source SHA256:fd9dcbbca57f79017c65000cd02d523f63c929d46b2522a6d4bed663186da418.
- Published SHA256:43fd33d59a1624b916cd0861f63d86c08ea6defe627ab264d5243bb51fdf7fa1;99,392 bytes.
- Independent expectations SHA256:5140e557fad8649478d3a091d8e62bc566b082fab08bb0f08325c49c3f7e1330. Nine frozen fixture/reference artifacts were prepared before producer GREEN, not fitted to output.
- actual-signed-published-01/: pinned isolated QA Python, pikepdf/QPDF, pypdf/Pillow and Poppler accepted full physical8-object/2-page accounting, decoded every RGB pixel/mask, exact xref/EOF, empty extraction, no extra source graph/metadata/history/attachments/forms. Positive source proofs establish actual visible/hidden text, vector/image, OCG, annotation/form/attachment/metadata/thumbnail/outline/old revision before removal. Raw canary searches are diagnostic, not removal proof.
- actual-signed-mutants-cbbd52575fac49cda6a32766762efa2b/:8 designated corruptions rejected for precise expected reasons (extra unreachable object, Info, metadata, hidden text, filter, trailing history, masked pixel, unmarked-page pixel). Captured original unchanged.

Decoded pixels/masks and separately rendered expected-image references use ZERO tolerance. Poppler image-edge resampling is calibrated, not hidden by larger tolerance. The external fixture is2 origin-zero/unrotated pages at72DPI; native crop/rotation/144DPI controls are separate evidence, not third-renderer qualification of every transform combination. Originals/private copies/backups remain explicitly unsanitized.

## Reviews and corrections

Initial oracle review required stronger worker-entitlement, write-after-substitution, independent144DPI and genuinely visible ON/OFF-layer controls. Added controls pass; independent Poppler ON/OFF calibration confirms white versus magenta. Native144DPI corner control exposed centered/unscaled rendering in the initial producer/oracle: explicit independently derived scaling now passes corners and every outside pixel. Encrypted-source classification was corrected without native page/box access before raw geometry admission.

Initial production review M1 found unqualified filters could silently fail in void source drawing. Native malformed-Flate/DecodeParms tests reproduced improper review return; bounded source admission now refuses all such filters/external-stream encodings. Full82 leaf tests pass. See production-review-initial.md and source-stream-remediation.md. Comprehensive signed-integration review found only the M2 issue addressed below; its focused follow-up is now closed.

## Final review M2 and refreshed execution

Comprehensive integration review found no High and only M2: inline-image filters bypass outer stream-dictionary checks. New native controls reproduced successful review return in leaf and signed prepare, including a BI marker split across two content payloads. RED4 passed/4 failed (527710E0-E663-4C6E-8E4E-B7FE1CFE920E), separate split RED0 passed/1 failed (23CD73DE-4C1F-4726-AE07-DDD3AE5E333D). Unfiltered inline-image red-pixel calibration passed; no successful blank Candidate/publication exploit is inferred.

The bounded raw scanner now rejects BI byte pairs in every stream and first-I/last-B payload endpoints before rendering. This intentionally also refuses benign marker occurrences in strings/comments/binary data and some boundary cases: explicit unsupported-profile false positives, not a general content parser or silent repair. No decoder/backend was added. Focused8 source controls +79 signed methods passed87/87 (082DFE69-A762-4594-A35F-394B06EA7DB0).

Final combined selection after M2: **744/744**, zero failed/skipped/not run (2364FB43-F9EF-47BE-BC8F-994013EA0BBC):524 protected/T020 +87 leaf/capture +79 signed +54 T022. Full result counts are independently parsed in final-combined-counts.json. Exact signed publication from that run is retained at signed-captures/88B7029C-D33E-4D54-A87B-501713064520; source/output hashes remain exactly those above. Pinned full external forensic rerun on those actual bytes passed with zero tolerance, actual-signed-published-final/. Eight previously executed signed-output mutants retain exact same original SHA256; their refusal receipts remain valid for these unchanged output bytes. A fresh normal product re-embed after tests passed strict signature/runtime/least-privilege checks, post-m2-normal-product-profile.json and post-m2-normal-build.txt. Only the scanner and two control files differ from comprehensive source review; m2-source-integrity.json records every other reviewed source unchanged. See inline-source-remediation.md and signed-integration-review-initial.md. Focused independent M2 review resolved the finding with no concrete remaining High/Medium issue in the bounded profile. See m2-review-final.md; final-qualification-manifest.json binds current reviewed source hashes, unchanged other comprehensive-review hashes, native results, normal product and actual external output evidence.

## Normal product and successor limits

Final normal Development Debug BuildProject was inspected separately from XCTest-resigned helpers. Initial stale embedded testing exceptions were preserved as failed profile evidence; a subsequent normal rebuild/re-embed passed strict signatures/Hardened Runtime, host unsandboxed and matched embedded/standalone worker bytes with only app-sandbox/get-task-allow. No settings were weakened or product manually resigned. See final-normal-product-profile.json/final-normal-build.txt. Actual compile file lists/final-source-membership.json prove worker-only leaf/verifier/adapter, app-only host checker and shared typed wire. Only four planned original client/coordinator/value/service source files changed; all other original fingerprints preserved.

Comprehensive and focused independent reviews are complete: **YES, zero substantiated High/Medium blockers remain within this documented bounded profile**. Parent verified exact reviewed hashes and all other reviewed production hashes unchanged after final744/744, normal signing and external output checks. T021 accepts only this prototype; future broader source support requires separate qualification. This remains a DEBUG qualification seam, not delivered Apply/marks UI, final US7 API or proof of real user disclosure interaction. Arbitrary-PDF semantics, all OCG states, filtered-source support, minimum-OS/hardware matrix, native peakRSS, secure media/memory erasure and hostile concurrent sameUID races are unqualified. T023/FoundationExit, T091 egress/SC007, remaining T016/T017/T019 gates and Release/DeveloperID/notarization remain separate. No offline/model-download requirement was restored.
