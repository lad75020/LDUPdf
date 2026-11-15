<!--
Sync Impact Report
- Version change: Spec Kit placeholders (no ratified version) -> 1.0.0 (initial ratification).
- Modified principles: generic placeholders -> seven testable macOS/PDF application principles.
- Defined sections: Platform & Product Constraints; Development Workflow & Quality Gates.
- Removed sections: template examples and placeholder text only.
- Deferred TODOs: None; feature specifications must declare the supported macOS deployment target.
-->
# LDUPdf Constitution

## Core Principles

### I. Native macOS Experience
The application MUST follow established macOS interaction and accessibility conventions. Primary workflows MUST be operable by keyboard and expose meaningful VoiceOver labels, roles, and states. Features MUST preserve standard window, menu, document-opening, saving, and cancellation behavior unless a documented product requirement justifies a deviation.

### II. Document Integrity and Safe PDF Handling
PDFs and their embedded content MUST be treated as untrusted input. Opening, viewing, annotating, or exporting a document MUST NOT modify the source file unless the user explicitly chooses an in-place replacement. Any such replacement MUST be confirmed and have a documented recovery strategy. Import, parse, and export failures MUST be reported without silently producing incomplete or misleading output. Feature specifications MUST state which page order, rotation, annotations, metadata, and other document properties an operation preserves.

### III. Explicit File Access and Least Privilege
The application MUST access only files and folders selected by the user or otherwise explicitly authorized by a feature. It MUST NOT recursively scan unrelated locations or broaden access beyond the selected scope. Persisted access MUST use the platform's security-scoped authorization mechanism where required and MUST be released when no longer needed. Denied, revoked, moved, missing, or inaccessible files MUST fail safely with an actionable explanation; diagnostics MUST NOT expose full paths by default.

### IV. Swift 6.4 and Safe Concurrency
The application MUST build with Swift 6.4 in Swift 6 language mode and keep strict-concurrency diagnostics enabled. Shared mutable state MUST have explicit actor or synchronization ownership; unsafe isolation and unchecked sendability escapes require a local rationale and focused tests. File I/O, document decoding, indexing, and other expensive work MUST NOT block the main actor. Long-running work MUST support cancellation and report progress without requiring views to own business logic.

### V. Privacy by Default
PDF contents, extracted text, annotations, filenames, paths, thumbnails, and derived indexes MUST be treated as private user data. The application MUST minimize copies and retention, keep processing on-device by default, and MUST NOT transmit document data or identifying metadata without an explicit user action and clear disclosure of what is sent and to whom. Any credentials introduced by a feature MUST be stored in Keychain rather than source code, logs, or plain-text preferences. Logs and diagnostics MUST redact document content and secrets.

### VI. Verifiable Quality
Every behavior change MUST have automated tests at the lowest practical level, with integration or UI coverage for consequential document workflows and platform interactions. Tests MUST cover relevant success, error, permission, and cancellation paths; PDF fixtures MUST be synthetic or approved for testing and MUST NOT contain private user documents. A change is complete only after the affected target builds and its relevant tests pass, or an explicit, evidence-backed exception is recorded in the feature plan.

### VII. Responsive and Recoverable Workflows
Large documents and expensive rendering, conversion, search, or export operations MUST keep the interface responsive, bound memory and concurrency, and provide visible progress where work is prolonged. Failures MUST distinguish retryable conditions from permanent or user-actionable errors. Operations that can be retried or interrupted MUST avoid duplicate or partial results and provide a safe recovery path.

## Platform & Product Constraints

LDUPdf is a native macOS application implemented in Swift 6.4. SwiftUI and Apple's document/platform frameworks SHOULD be preferred; AppKit or PDFKit MAY be used where their native capabilities are required. Each feature specification MUST identify its minimum supported macOS version, API availability constraints, user-visible behavior, file-access scope, and document-fidelity expectations. Third-party dependencies MUST be justified, kept to the smallest practical set, and isolated behind maintainable interfaces when they handle document data or persistence.

## Development Workflow & Quality Gates

Feature specifications and plans MUST identify the applicable principles above and define observable acceptance criteria. Plans MUST include implementation and verification tasks for each affected user workflow, data boundary, and failure mode. Tests are required for new behavior and regressions; skipped or infeasible checks MUST be explained with evidence and follow-up risk. Review MUST verify document integrity, authorization scope, privacy, concurrency isolation, accessibility, and error handling where applicable. No feature may be marked complete solely because it compiles or because a checklist was updated.

## Governance

This constitution is the project's governing standard for feature specifications, plans, implementation, and review. If a feature cannot comply, its specification MUST name the affected principle, explain the necessity and risks, and define compensating safeguards and verification before implementation; the project owner must explicitly accept that exception. Amendments require an explicit rationale and an update to the version and last-amended date. Versioning follows semantic versioning: MAJOR for incompatible governance changes, MINOR for new principles or materially expanded requirements, and PATCH for clarifications that do not change obligations. Every feature review MUST assess compliance and record any accepted exception in the feature artifacts.

**Version**: 1.0.0 | **Ratified**: 2026-11-11 | **Last Amended**: 2026-11-11
