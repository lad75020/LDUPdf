# US6 / Q6 — Partial qualification

T074 is closed by owner decision on the available evidence. This is not full Q6 qualification. Qualification is limited to the existing Open/Edit and no-overwrite Save As workflow; no in-place writes, new file authority, or signing fallback.

## Canonical results

- Base: `c51db18`. `BuildProject` for testing succeeded. Five focused hosted controls passed: background-filled flattening, partial-background coverage, refusal of unsupported background paint, cancellation with no output, and signing eligibility under restricted permissions. See `Documentation/Evidence/T074/hosted-controls.xcresult`.
- The native Fill → Save As → reopen case reached saved-byte readback. Field inventory, group state, exact selected list values and indices, and changed appearance payload assertions passed; the PDFKit annotation-only render of the Topics widget was byte-identical. This is a failed XCTest, not a native pass. The diagnostic rerun reproduced the failure and retained both exact PDFs before reopening.
- Poppler 26.11.0 rendered the Topics widget from the exported PDFs at 144 DPI (page 1, PDF bounds `[30,150,140,198]`). Only Design is highlighted in the source; Design and Quality are highlighted in the saved copy. 13,348 of 21,120 cropped pixels differ. This demonstrates a render change in a separate reader, not a fix to the PDFKit assertion or evidence about every widget. See `Documentation/Evidence/T074/topics-{source,saved}.png` and `fill-capture-before-reopen.xcresult`.
- The combined native flatten/cancel case was canceled at the 180-second run boundary; it did not finish its reopen checks. The native typed-signature case stopped before placement: XCTest did not observe the expected “No position selected” accessibility value (`canonical-typed-signature-red.xcresult`). Drawn signature, Release bridge resolution, and live signed Save As are not qualified by this pass.

## Deferred verification (technical debt)

- Reconcile the failing Topics PDFKit appearance assertion against independent saved-PDF rendering; preserve the current failure receipt.
- Complete native selective-flatten cancellation, reopen, and unchanged-widget checks. Resolve the typed-signature accessibility failure and qualify both typed and drawn saved marks.
- Complete Release bridge and live certificate-signed Save As qualification before claiming either capability is qualified. This closure does not enable live signing.
- Run the SC-008 participant study; no comprehension result is claimed.

## SC-008 participant protocol (prepared, not run)

Recruit first-time users of the app. Before seeing the results, fix the sample size and success criterion. Use a fresh app session and owned synthetic documents only. Show the shipping signing options and the saved output of placing a visible mark. Present a separately prepared, verified certificate-signed PDF for comparison; identify it as supplied, not created by LDUPdf. Counterbalance presentation order across participants. Do not coach, explain the answers, or expose real credentials.

Ask each participant to identify which output contains a visible mark only, which includes a cryptographically verifiable signature, and what placing a mark establishes about certificate trust. Score a participant correct only if they distinguish both outputs and do not attribute certificate verification or trust to the visible mark. Record anonymous answers, order, and task completion. Report correct / completed and all incomplete sessions separately. SC-008 passes only if at least 90% of completed participants answer correctly; labels and automation do not count. No participant results exist yet.
