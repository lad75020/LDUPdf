#if DEBUG
import AppKit
import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// T017 source-only E2 gates. No refusal counts as positive qualification.
/// PDFKit authoring is an isolated framework prototype, not a host editing path.
/// Each Foundation variant sends its actual authored bytes through the signed
/// PDFium -> PDFKit stage, including the existing independent native inventory.
/// Historical flatten selector names are retained; structural AP reuse/detach
/// now precedes the unchanged strict PDFium/PDFKit preservation transitions.
@MainActor final class PlatformQualificationTests: XCTestCase {
    func testStructuralMalformedUnencryptedSourceIsNotPermissionDenial() async throws {
        try await work {
            // A token or parser/crypto exception is not evidence of protection.
            // The first input even contains the token /Encrypt as plain bytes.
            for bytes in [Data("%PDF-1.7\nmalformed /Encrypt\n".utf8), Data("unrecognized bytes".utf8)] {
                var composed = false
                XCTAssertThrowsError(try PDFKitSelectedAppearanceProbe.flatten(bytes, selection: .init(pageIndex: 0,
                    annotationNames: ["requested-id"], acknowledgedLossOfEditability: true)) { _ in
                    composed = true
                    throw PDFKitSelectedAppearanceProbe.Failure.verificationFailed
                }) { error in
                    XCTAssertEqual(error as? PDFKitSelectedAppearanceProbe.Failure, .unsupportedContent)
                }
                XCTAssertFalse(composed)
            }
            XCTAssertThrowsError(try PDFKitSelectedAppearanceProbe.prepare(E2PlatformPDF.registeredFlattenInput(),
                selection: .init(pageIndex: 0, annotationNames: ["absent-id"], acknowledgedLossOfEditability: true))) { error in
                XCTAssertEqual(error as? PDFKitSelectedAppearanceProbe.Failure, .unsupportedContent)
            }
        }
    }

    /// Representation diagnostic ONLY. A pass distinguishes two rendering paths;
    /// it does not qualify flatten or replace ANY existing zero-pixel assertion.
    func testDiagnosticStoredAPCarrierSeparatesWidgetRenderingFromPlacement() async throws {
        let evidence = try await work { () throws -> (Data, Data, Data) in
            let source = E2PlatformPDF.registeredFlattenInput()
            let carrier = E2PlatformPDF.registeredStoredAPCarrierInput()
            let prepared = try PDFKitSelectedAppearanceProbe.prepare(source, selection: .init(pageIndex: 0,
                annotationNames: ["flatten-square", "flatten-field"], acknowledgedLossOfEditability: true))
            let original = try E2PlatformAudit(source), control = try E2PlatformAudit(carrier)
            // Same glyph operators, font/resource payload, BBox, Matrix and Rect.
            // Only the new control's selected carrier is a Stamp, not a Widget.
            XCTAssertEqual(try original.rect("flatten-field"), try control.rect("flatten-field"))
            XCTAssertEqual(try E2StructuralEvidence.appearance(original, "flatten-field"),
                try E2StructuralEvidence.appearance(control, "flatten-field"))
            return (source, carrier, prepared.candidatePDF)
        }
        retain(evidence.0, name: "T017-render-path-widget-source")
        retain(evidence.1, name: "T017-render-path-stored-AP-carrier")
        retain(evidence.2, name: "T017-render-path-direct-candidate")
        try await work {
            // Every render uses the exact existing 300x300 PDFKit page.draw
            // matrix with displaysAnnotations=true, not a raster-PDF substitute.
            let widget = try E2PlatformPDF.visible(evidence.0, page: 0)
            let storedAP = try E2PlatformPDF.visible(evidence.1, page: 0)
            let candidate = try E2PlatformPDF.visible(evidence.2, page: 0)
            XCTAssertEqual(storedAP, candidate,
                "Unmodified AP paint via a non-widget carrier must match the direct Form invocation")
            XCTAssertNotEqual(widget, storedAP,
                "Diagnostic hypothesis: the captured discrepancy is specific to PDFKit's Widget rendering path")
        }
    }

    /// Isolate the mandatory resave failure from both qpdf and PDFium. A failure
    /// here is real preservation failure, never a waiver of the signed test.
    func testStructuralUnselectedWidgetAPSurvivesNoEditPDFKitSerialization() async throws {
        let pair = try await work { () throws -> (Data, Data) in
            let source = E2PlatformPDF.structuralInput(grouped: true)
            return (source, try E2PlatformPDF.edit(source) { _ in })
        }
        retain(pair.0, name: "T017-unselected-AP-before-no-edit-PDFKit")
        retain(pair.1, name: "T017-unselected-AP-after-no-edit-PDFKit")
        try await work {
            let source = try E2PlatformAudit(pair.0), saved = try E2PlatformAudit(pair.1)
            XCTAssertEqual(try E2StructuralEvidence.appearance(source, "group-survivor"),
                try E2StructuralEvidence.appearance(saved, "group-survivor"),
                "No-edit PDFKit serialization must preserve the unselected original AP and every resource property")
            XCTAssertEqual(try E2StructuralEvidence.annotation(source, "group-survivor"),
                try E2StructuralEvidence.annotation(saved, "group-survivor"))
            XCTAssertEqual(try source.text("group-survivor", "V"), try saved.text("group-survivor", "V"))
        }
    }

    // These added tests deliberately use only baseline public helper interfaces:
    // prepare/flatten, existing signed mode, E2PlatformPDF/Audit and CoreGraphics.
    // Parent can compile/run them against the unchanged producer for real RED.
    func testStructuralDirectRegisteredCandidateRenderPreservation() async throws {
        let pair = try await work { () throws -> (Data, Data) in
            let source = E2PlatformPDF.registeredFlattenInput()
            let prepared = try PDFKitSelectedAppearanceProbe.prepare(source, selection: .init(pageIndex: 0,
                annotationNames: ["flatten-square", "flatten-field"], acknowledgedLossOfEditability: true))
            return (source, prepared.candidatePDF)
        }
        retain(pair.0, name: "T017-structural-direct-source")
        retain(pair.1, name: "T017-structural-direct-candidate")
        try await work {
            try E2StructuralEvidence.requireStoredFlatten(pair.0, pair.1)
        }
    }

    func testStructuralTerminalDetachKeepsRegisteredSurvivorsAndFlags() async throws {
        try await work {
            for source in [E2PlatformPDF.registeredFlattenInput(), E2PlatformPDF.structuralInput(separateTerminal: true)] {
                let original = source
                let prepared = try PDFKitSelectedAppearanceProbe.prepare(source, selection: .init(pageIndex: 0,
                    annotationNames: ["flatten-square", "flatten-field"], acknowledgedLossOfEditability: true))
                let before = try E2PlatformAudit(source), after = try E2PlatformAudit(prepared.basePDF)
                try before.requireField(named: "flatten-field", type: "Tx")
                XCTAssertEqual(try after.fieldNames(), ["keep-field"])
                XCTAssertNil(after.optionalAnnotation("flatten-field")); XCTAssertNil(after.optionalAnnotation("flatten-square"))
                for id in ["keep-field", "keep-link", "keep-stamp", "keep-note"] {
                    XCTAssertEqual(try E2StructuralEvidence.annotation(before, id), try E2StructuralEvidence.annotation(after, id))
                }
                try E2PlatformAudit.untouched(source, prepared.basePDF)
                XCTAssertEqual(try before.basePixels(page: 0), try after.basePixels(page: 0))
                try E2StructuralEvidence.requireStoredFlatten(source, prepared.candidatePDF)
                XCTAssertEqual(source, original)
            }
        }
    }

    func testStructuralSelectedAPRetainsFontClipAndDecodedResourcePayload() async throws {
        try await work {
            let source = E2PlatformPDF.structuralInput(), original = source
            let before = try E2PlatformAudit(source)
            let expected = try E2StructuralEvidence.appearance(before, "flatten-field")
            let prepared = try PDFKitSelectedAppearanceProbe.prepare(source, selection: .init(pageIndex: 0,
                annotationNames: ["flatten-square", "flatten-field"], acknowledgedLossOfEditability: true))
            let forms = try E2StructuralEvidence.overlayForms(prepared.overlayPDF)
            XCTAssertTrue(forms.contains(expected), "Original AP/BBox/Matrix, local clip, font dictionary and opaque decoded resource bytes must survive exactly")
            try E2PlatformPDF.requireSelectedVectorOverlay(prepared.overlayPDF)
            XCTAssertEqual(try before.basePixels(page: 0), try E2PlatformAudit(prepared.basePDF).basePixels(page: 0))
            XCTAssertEqual(source, original)
        }
    }

    func testStructuralPartialFieldGroupKeepsSiblingDefinitionValueAndAppearance() async throws {
        try await work {
            let source = E2PlatformPDF.structuralInput(grouped: true)
            let before = try E2PlatformAudit(source)
            let prepared = try PDFKitSelectedAppearanceProbe.prepare(source, selection: .init(pageIndex: 0,
                annotationNames: ["flatten-square", "flatten-field"], acknowledgedLossOfEditability: true))
            let after = try E2PlatformAudit(prepared.basePDF)
            try E2StructuralEvidence.requireSurvivingGroup(after)
            XCTAssertEqual(try E2StructuralEvidence.annotation(before, "group-survivor"),
                try E2StructuralEvidence.annotation(after, "group-survivor"))
            XCTAssertFalse(try after.fieldNames().contains("flatten-field"))
            try E2PlatformAudit.untouched(source, prepared.basePDF)
        }
    }

    func testStructuralAnnotationOnlySelectionKeepsUnselectedWidgetAndGroup() async throws {
        try await work {
            let source = E2PlatformPDF.structuralInput(grouped: true), before = try E2PlatformAudit(source)
            let prepared = try PDFKitSelectedAppearanceProbe.prepare(source, selection: .init(pageIndex: 0,
                annotationNames: ["flatten-square"], acknowledgedLossOfEditability: true))
            let after = try E2PlatformAudit(prepared.candidatePDF)
            try E2StructuralEvidence.requireStoredFlatten(source, prepared.candidatePDF, selected: ["flatten-square"])
            XCTAssertNil(after.optionalAnnotation("flatten-square"))
            XCTAssertEqual(try before.fieldNames(), try after.fieldNames())
            for id in ["flatten-field", "group-survivor", "keep-field", "keep-link", "keep-stamp"] {
                XCTAssertEqual(try E2StructuralEvidence.annotation(before, id), try E2StructuralEvidence.annotation(after, id))
            }
        }
    }

    func testStructuralRefusesAmbiguousUnregisteredMissingAPMatrixAndCycles() async throws {
        try await work {
            for variant in ["ambiguous", "unregistered", "missingAP", "matrix", "cycle", "resourceCycle", "undeclaredLength", "action"] {
                var composed = false
                XCTAssertThrowsError(try PDFKitSelectedAppearanceProbe.flatten(
                    E2PlatformPDF.structuralInput(refusal: variant), selection: .init(pageIndex: 0,
                        annotationNames: ["flatten-square", "flatten-field"], acknowledgedLossOfEditability: true)) { _ in
                    composed = true
                    throw PDFKitSelectedAppearanceProbe.Failure.verificationFailed
                }) { error in
                    XCTAssertEqual(error as? PDFKitSelectedAppearanceProbe.Failure, .unsupportedContent, variant)
                }
                XCTAssertFalse(composed, "Refuse \(variant) before returning prepared bytes to composition")
            }
        }
    }

    func testStructuralPartialGroupThroughFoundationPreservesAndRefillsSibling() async throws {
        let source = E2PlatformPDF.structuralInput(grouped: true)
        let mode = try XCTUnwrap(FoundationQualificationMode(rawValue: "platformSelectedFlatten"))
        var product = Data()
        try await withFiles(source) { files, client in
            client.armFoundationForQualification(mode)
            let reply = try await client.execute(files.request(), credential: nil, sources: [files.source], stages: [files.stage])
            XCTAssertNil(reply.error); XCTAssertNotNil(reply.stage); XCTAssertNotNil(reply.cleanup)
            XCTAssertTrue(client.foundationDrained)
            product = try await files.readStage()
            let original = try await files.readSource(); XCTAssertEqual(original, source)
        }
        let output = product
        retain(source, name: "T017-partial-group-source")
        retain(output, name: "T017-partial-group-stage")
        try await work {
            let before = try E2PlatformAudit(source), after = try E2PlatformAudit(output)
            try E2StructuralEvidence.requireSurvivingGroup(after)
            XCTAssertEqual(try E2StructuralEvidence.semanticAnnotation(before, "group-survivor"),
                try E2StructuralEvidence.semanticAnnotation(after, "group-survivor"),
                "All survivor properties and decoded AP bytes must survive lossless stream re-encoding")
            try E2StructuralEvidence.requireStoredFlatten(source, output)
            try before.requireBaseOutsideSelectionEquals(after, rectangles: [[20,40,80,65], [20,90,140,115]])
            try E2PlatformAudit.untouched(source, output)
        }
        let refill = try await work { try E2PlatformPDF.edit(output) { document in
            try E2PlatformPDF.find(document, "group-survivor").widgetStringValue = "survivor edited"
        } }
        let checked = try await roundTrip(refill, path: .foundation)
        try await work { XCTAssertEqual(try E2PlatformAudit(checked).text("group-survivor", "V"), "survivor edited") }
    }

    func testStructuralProtectedSourceRefusesBeforeComposition() async throws {
        try await work {
            let source = try E2PlatformPDF.protected(edit: true)
            var composed = false
            XCTAssertThrowsError(try PDFKitSelectedAppearanceProbe.flatten(source, selection: .init(pageIndex: 0,
                annotationNames: ["keep-note"], acknowledgedLossOfEditability: true)) { _ in
                composed = true
                throw PDFKitSelectedAppearanceProbe.Failure.verificationFailed
            }) { error in
                XCTAssertEqual(error as? PDFKitSelectedAppearanceProbe.Failure, .permissionDenied)
            }
            XCTAssertFalse(composed)
            try E2PlatformPDF.requireProtection(source)
        }
        // This is the structural subset refusal ONLY. Both original ordinary
        // user/owner protection round-trip tests above remain required positives.
    }

    func testAnnotationCreateEditAppearancePDFKitOnly() async throws { try await annotations(.pdfkit) }
    func testAnnotationCreateEditAppearanceThroughFoundation() async throws { try await annotations(.foundation) }
    func testExistingTextFieldValuePDFKitOnly() async throws { try await existingTextFieldValue(.pdfkit) }
    func testExistingTextFieldValueThroughFoundation() async throws { try await existingTextFieldValue(.foundation) }
    func testReplyIRTPopupPDFKitOnly() async throws {
        try XCTSkipIf(true, "Owner-deferred new form/reply authoring, 2026-11-12; not qualification evidence")
        try await replies(.pdfkit) }
    func testReplyIRTPopupThroughFoundation() async throws {
        try XCTSkipIf(true, "Owner-deferred new form/reply authoring, 2026-11-12; not qualification evidence")
        try await replies(.foundation) }
    func testTextCheckboxChoiceAuthoringAndValuesPDFKitOnly() async throws {
        try XCTSkipIf(true, "Owner-deferred new form/reply authoring, 2026-11-12; not qualification evidence")
        try await forms(.pdfkit) }
    func testTextCheckboxChoiceAuthoringAndValuesThroughFoundation() async throws {
        try XCTSkipIf(true, "Owner-deferred new form/reply authoring, 2026-11-12; not qualification evidence")
        try await forms(.foundation) }
    func testRadioGroupAuthoringAndValuesPDFKitOnly() async throws {
        try XCTSkipIf(true, "Owner-deferred new form/reply authoring, 2026-11-12; not qualification evidence")
        try await radios(.pdfkit) }
    func testRadioGroupAuthoringAndValuesThroughFoundation() async throws {
        try XCTSkipIf(true, "Owner-deferred new form/reply authoring, 2026-11-12; not qualification evidence")
        try await radios(.foundation) }
    func testSignatureFieldPresencePDFKitOnly() async throws {
        try XCTSkipIf(true, "Owner-deferred new form/reply authoring, 2026-11-12; not qualification evidence")
        try await signatureFields(.pdfkit) }
    func testSignatureFieldPresenceThroughFoundation() async throws {
        try XCTSkipIf(true, "Owner-deferred new form/reply authoring, 2026-11-12; not qualification evidence")
        try await signatureFields(.foundation) }
    func testSelectedAnnotationAndFieldFlattenPDFKitAppearanceWithPDFiumComposition() async throws { try await flatten(.pdfkit) }
    func testSelectedAnnotationAndFieldFlattenThroughFoundation() async throws { try await flatten(.foundation) }
    func testSelectedRegisteredFieldFlattenThroughFoundation() async throws { try await flatten(.foundation, registeredField: true) }
    func testPasswordRolesAndAuthoredPermissionsPDFKitOnly() async throws { try await protection(.pdfkit) }
    func testPasswordRolesAndAuthoredPermissionsThroughFoundation() async throws { try await protection(.foundation) }

    /// Standalone Apply writer reproduction on owned fixtures. Drift is an observation.
    func testT077ApplyPDFKitWriterFidelityDiagnostic() async {
        for (label, source, pages) in [("e1", E1SyntheticPDF.make(), 1),
                                       ("e2", E2PlatformPDF.registeredFlattenInput(), 2)] {
            let name = "T077-apply-\(label)"
            retain(source, name: "\(name)-before")
            let before = await retainApplyInventory(source, password: nil, name: "\(name)-before")
            do {
                let output = try await work {
                    try NativeExecutionLane.queue.sync { try T077ApplyWriterDiagnostic.write(source, pages: pages) }
                }
                retain(output, name: "\(name)-after")
                let after = await retainApplyInventory(output, password: T077ApplyWriterDiagnostic.owner,
                                                       name: "\(name)-after")
                var report = ["Standalone PDFKit Apply reproduction (\(label))",
                              "Before PDF SHA-256 \(E2PlatformPDF.hash(source))",
                              "After PDF SHA-256 \(E2PlatformPDF.hash(output))"]
                defer {
                    retain(Data(report.joined(separator: "\n").utf8), name: "\(name)-report", type: "public.plain-text")
                }
                if let before, let after {
                    do {
                        report += try T077ApplyWriterDiagnostic.graphChanges(before, after)
                    } catch {
                        report.append("Independent graph comparison failed: \(error)")
                        XCTFail("\(name) independent graph comparison failed")
                    }
                } else {
                    report.append("Independent graph comparison incomplete")
                }
                do {
                    report += try await work {
                        try NativeExecutionLane.queue.sync {
                            try T077ApplyWriterDiagnostic.readback(source, output, pages: pages)
                        }
                    }
                } catch {
                    report.append("Security or PDFKit metadata readback failed: \(error)")
                    XCTFail("\(name) security or PDFKit metadata readback failed")
                }
            } catch {
                XCTFail("\(name) writer could not complete: \(error)")
            }
        }
    }

    private func retainApplyInventory(_ bytes: Data, password: String?, name: String) async -> Data? {
        do {
            let inventory = try await work {
                try NativeExecutionLane.queue.sync { try LDUPdfNativeStage.preservation(bytes, password: password) }
            }
            retain(inventory, name: "\(name)-inventory", type: "public.json")
            return inventory
        } catch {
            XCTFail("\(name) independent inventory unavailable: \(error)")
            return nil
        }
    }

    // SDK observations can include retained encryption or drift. This selector calibrates the probes.
    func testT077OwnerAuthenticatedPDFKitSerializationCalibration() async throws {
        let (cleartext, input) = try await work {
            try NativeExecutionLane.queue.sync {
                let cleartext = try E2PlatformPDF.seed()
                return (cleartext, try E2PlatformPDF.protected(edit: true, cleartext: cleartext))
            }
        }
        retain(cleartext, name: "T077-cleartext-calibrant")
        retain(input, name: "T077-protected-source")

        let output = try await work {
            try NativeExecutionLane.queue.sync {
                try T077SerializationCalibration.serialize(input, calibrant: cleartext)
            }
        }
        if let output { retain(output, name: "T077-dataRepresentation-no-options") }
        let observations = try await work {
            try NativeExecutionLane.queue.sync {
                try T077SerializationCalibration.observe(input, output: output, calibrant: cleartext)
            }
        }
        let report = XCTAttachment(string: observations.joined(separator: "\n"))
        report.name = "T077-dataRepresentation-no-options-readback"
        report.lifetime = .keepAlways
        add(report)
    }

    func testStoredAppearanceRefusesStaleTextDirectAndFoundation() async throws {
        for variant in ["stale", "empty-stale"] {
            try await requireContractRefusal(E2PlatformPDF.contractInput(refusal: variant), gate: "stale-appearance")
        }
    }
    func testStoredAppearanceRefusesMissingDirectAndFoundation() async throws {
        try await requireContractRefusal(E2PlatformPDF.contractInput(refusal: "missing"), gate: "missing-appearance")
        try await requireContractRefusal(E2PlatformPDF.contractInput(kind: "checkbox", refusal: "missing-state"), gate: "missing-appearance")
    }
    func testStoredAppearanceRefusesNeedAppearancesDirectAndFoundation() async throws {
        try await requireContractRefusal(E2PlatformPDF.contractInput(refusal: "need"), gate: "need-appearances")
    }
    func testStoredAppearanceRefusesCheckboxDisagreementDirectAndFoundation() async throws {
        try await requireContractRefusal(E2PlatformPDF.contractInput(kind: "checkbox", refusal: "state"), gate: "stale-appearance")
    }
    func testStoredAppearanceRefusesUnprovableTextDirectAndFoundation() async throws {
        for variant in ["encoding", "cid", "hex", "escape", "nested", "text-matrix", "multiline", "password", "comb", "rich", "choice"] {
            try await requireContractRefusal(E2PlatformPDF.contractInput(refusal: variant),
                gate: variant == "choice" ? "selected-field-type" : "stale-appearance")
        }
    }
    func testStoredAppearanceRefusesInconsistentLengthDirectAndFoundation() async throws {
        try await requireContractRefusal(E2PlatformPDF.contractInput(refusal: "length"), gate: "inconsistent-stream-length")
    }
    func testStoredAppearanceRefusesUnregisteredWidgetDirectAndFoundation() async throws {
        // Preserve the existing fixed registration gate and typed code.
        try await requireContractRefusal(E2PlatformPDF.contractInput(refusal: "unregistered"), gate: "unregistered-page-field")
    }
    func testOriginalPDFKitMalformedFlattenInputRefusesWithoutRepair() async throws {
        let source = try await work { try E2PlatformPDF.originalPDFKitMalformedFlattenInput() }
        retain(source, name: "T017-original-PDFKit-malformed-input")
        try await work {
            let audit = try E2PlatformAudit(source)
            XCTAssertNotNil(audit.optionalAnnotation("flatten-field"))
            XCTAssertFalse(try audit.fieldNames().contains("flatten-field"), "Keep the original unregistered input as a negative")
        }
        // The original also has a font stream without /Length. Strict extent
        // admission precedes selection/registration; no repair is authorized.
        try await requireContractRefusal(source, gate: "undeclared-stream-length")
    }
    func testStoredAppearanceFreshTextButtonAndEmptyPositives() async throws {
        try await work {
            for kind in ["text", "runs", "checkbox", "radio", "push", "empty"] {
                let source = E2PlatformPDF.contractInput(kind: kind), original = source
                var composed = false
                let output = try PDFKitSelectedAppearanceProbe.flatten(source, selection: .init(pageIndex: 0,
                    annotationNames: ["flatten-square", "flatten-field"], acknowledgedLossOfEditability: true)) { prepared in
                    composed = true
                    return prepared.candidatePDF
                }
                XCTAssertTrue(composed, kind)
                try E2StructuralEvidence.requireStoredFlatten(source, output)
                let after = try E2PlatformAudit(output)
                XCTAssertNil(after.optionalAnnotation("flatten-field")); XCTAssertNil(after.optionalAnnotation("flatten-square"))
                XCTAssertFalse(try after.fieldNames().contains("flatten-field"))
                try E2PlatformAudit.untouched(source, output)
                XCTAssertEqual(source, original)
            }
        }
    }
    func testStoredAppearanceFreshRunsAndCheckboxThroughFoundation() async throws {
        let mode = try XCTUnwrap(FoundationQualificationMode(rawValue: "platformSelectedFlatten"))
        for kind in ["runs", "checkbox", "empty"] {
            let source = E2PlatformPDF.contractInput(kind: kind)
            try await withFiles(source) { files, client in
                client.armFoundationForQualification(mode)
                let reply = try await client.execute(files.request(), credential: nil, sources: [files.source], stages: [files.stage])
                XCTAssertNil(reply.error); XCTAssertNotNil(reply.stage); XCTAssertNotNil(reply.cleanup)
                XCTAssertTrue(client.foundationDrained)
                let output = try await files.readStage(), original = try await files.readSource()
                XCTAssertEqual(original, source)
                try await work {
                    try E2StructuralEvidence.requireStoredFlatten(source, output)
                    let after = try E2PlatformAudit(output)
                    XCTAssertNil(after.optionalAnnotation("flatten-field")); XCTAssertNil(after.optionalAnnotation("flatten-square"))
                    XCTAssertFalse(try after.fieldNames().contains("flatten-field"))
                    try E2PlatformAudit.untouched(source, output)
                }
            }
        }
    }
    func testStoredAppearanceBackgroundFillDirectAndFoundation() async throws {
        let text = "BT /F1 12 Tf 2 8 Td (FIXED VALUE) Tj ET"
        try await requireReviewPositive(E2PlatformPDF.backgroundFillInput("0.2 0.4 0.6 rg 0 0 120 25 re f 0 g \(text)"))
        try await requireReviewPositive(E2PlatformPDF.backgroundFillInput(
            "q 0.3 g 0.125 0.125 119.75 24.75 re f Q q 1 2 100 20 re W n 1 g \(text) Q"))
    }

    func testStoredAppearanceRefusesInvalidBackgroundFillDirectAndFoundation() async throws {
        let fill = "0.5 g 0 0 120 25 re f"
        let text = "BT /F1 12 Tf 2 8 Td (FIXED VALUE) Tj ET"
        for payload in [
            "\(fill) 0.5 0.5 0.5 rg \(text)",
            // Text inherits the fill colour when none is set after it: indistinguishable, refused.
            "0.2 0.4 0.6 rg 0 0 120 25 re f \(text)",
            "q 0 0 120 25 re W n \(fill) Q \(text)",
            "\(fill) 0 g BT /F1 0.000000000001 Tf 2 8 Td (FIXED VALUE) Tj ET"
        ] {
            try await requireContractRefusal(E2PlatformPDF.backgroundFillInput(payload), gate: "stale-appearance")
        }
    }

    func testSurvivorSemanticEvidenceDetectsDecodedByteValueAndMissingKey() async throws {
        try await work {
            let source = E2PlatformPDF.survivorEvidenceInput()
            let expected = try E2StructuralEvidence.semanticAnnotation(E2PlatformAudit(source), "keep-field")
            for change in ["byte", "value", "missing", "ap-value", "ap-missing"] {
                let changed = E2PlatformPDF.survivorEvidenceInput(change: change)
                XCTAssertNotEqual(expected, try E2StructuralEvidence.semanticAnnotation(E2PlatformAudit(changed), "keep-field"), change)
            }
            let recoded = try E2PlatformAudit(E2PlatformPDF.survivorEvidenceInput(change: "encoding"))
            XCTAssertNotEqual(try E2StructuralEvidence.annotation(E2PlatformAudit(source), "keep-field"),
                try E2StructuralEvidence.annotation(recoded, "keep-field"), "The exact evidence must still see the different container")
            XCTAssertEqual(expected, try E2StructuralEvidence.semanticAnnotation(recoded, "keep-field"))
            // Also exercise the downstream serializer's actual encoding choice.
            let encoded = try E2PlatformPDF.edit(source) { _ in }
            XCTAssertEqual(expected, try E2StructuralEvidence.semanticAnnotation(E2PlatformAudit(encoded), "keep-field"))
        }
    }

    func testReviewTextVisibilityRefusalsDirectAndFoundation() async throws {
        for variant in ["clipped", "outside", "white-gray", "white-rgb", "path-old", "zero-clip",
                        "empty-intersection", "stroke-text", "invisible-text", "cm", "cmyk"] {
            try await requireContractRefusal(E2PlatformPDF.reviewInput(variant), gate: "stale-appearance")
        }
    }

    func testReviewVisibleClippedBlackAndDeviceColourPositivesDirectAndFoundation() async throws {
        for variant in ["visible", "gray", "rgb", "restored-colour", "even-odd-clip", "text-position"] {
            try await requireReviewPositive(E2PlatformPDF.reviewInput(variant))
        }
    }

    func testReviewNonzeroBBoxScaledMatrixPlacementDirectAndFoundation() async throws {
        let source = E2PlatformPDF.reviewInput("geometry")
        retain(source, name: "T017-matrix-source")
        let reference = try await work {
            try E2StoredAPReference.build(source, selected: ["flatten-square", "flatten-field"])
        }
        retain(reference, name: "T017-matrix-plain-stored-AP-reference")
        let products = try await work { () throws -> (Data, Data, Data) in
            let prepared = try PDFKitSelectedAppearanceProbe.prepare(source, selection: .init(pageIndex: 0,
                annotationNames: ["flatten-square", "flatten-field"], acknowledgedLossOfEditability: true))
            return (prepared.basePDF, prepared.overlayPDF, prepared.candidatePDF)
        }
        retain(products.0, name: "T017-matrix-direct-base")
        retain(products.1, name: "T017-matrix-direct-overlay")
        retain(products.2, name: "T017-matrix-direct-candidate")
        // Retain exact bytes BEFORE the existing full-quality oracle runs.
        // Keep source geometry and producer intact; the reference invokes the
        // original AP from page content, without selected-annotation placement.
        try await work {
            try E2StructuralEvidence.requireStoredFlatten(source, products.2)
            try E2PlatformAudit.untouched(source, products.2)
            try E2StructuralEvidence.requireReviewSurvivors(source, products.2)
        }
        let mode = try XCTUnwrap(FoundationQualificationMode(rawValue: "platformSelectedFlatten"))
        try await withFiles(source) { files, client in
            client.armFoundationForQualification(mode)
            let reply = try await client.execute(files.request(), credential: nil, sources: [files.source], stages: [files.stage])
            let output = try await files.readStage()
            retain(output, name: "T017-matrix-signed-stage")
            XCTAssertNil(reply.error); XCTAssertNotNil(reply.stage); XCTAssertNotNil(reply.cleanup)
            XCTAssertTrue(try XCTUnwrap(client.lastFoundationObservationForQualification).wrote)
            XCTAssertTrue(client.foundationDrained)
            let original = try await files.readSource()
            XCTAssertEqual(original, source)
            try await work {
                try E2StructuralEvidence.requireStoredFlatten(source, output)
                try E2PlatformAudit.untouched(source, output)
                try E2StructuralEvidence.requireReviewSurvivors(source, output)
            }
        }
    }

    func testFollowupStoredAPReferencePreservesInnerMatrixAndRejectsGeometryLoss() async throws {
        try await work {
            let source = E2PlatformPDF.reviewInput("geometry"), original = try E2PlatformAudit(source)
            let reference = try E2StoredAPReference.build(source, selected: ["flatten-square", "flatten-field"])
            let audit = try E2PlatformAudit(reference)
            let draws = try E2DrawnStoredForms.forms(XCTUnwrap(audit.document.page(at: 1)))
            for (id, rect) in [("flatten-square", [Double(20), 40, 80, 65]),
                               ("flatten-field", [Double(20), 90, 140, 115])] {
                XCTAssertEqual(try original.rect(id), rect)
                XCTAssertNil(audit.optionalAnnotation(id), "Selected APs must draw through page content, without an annotation consumer")
                let evidence = try E2StructuralEvidence.semanticStream(E2StructuralEvidence.normalAppearance(original, id))
                XCTAssertTrue(draws.contains { $0.evidence == evidence && $0.rect == rect && !$0.emptyClip },
                    "A real page Form invocation must retain original decoded AP bytes/BBox/Matrix/all resources at the source Rect")
            }
            XCTAssertFalse(try audit.fieldNames().contains("flatten-field"))
            XCTAssertNoThrow(try E2StructuralEvidence.requireOutputDraws(source, reference, selected: ["flatten-square", "flatten-field"]))
            try E2StructuralEvidence.requireReviewSurvivors(source, reference)
            try E2PlatformAudit.untouched(source, reference)
            let expected = try E2PlatformPDF.visible(reference, page: 0)
            let correct = E2PlatformPDF.followupGeometryOracleOutput()
            XCTAssertEqual(expected, try E2PlatformPDF.visible(correct, page: 0),
                "An independent hand-authored control invokes the ORIGINAL APs with the captured normative placement")
            try E2StructuralEvidence.requireStoredFlatten(source, correct)
            for change in ["matrix", "position", "clip"] {
                let bad = E2PlatformPDF.followupGeometryOracleOutput(change)
                XCTAssertNotEqual(expected, try E2PlatformPDF.visible(bad, page: 0), change)
                if change != "clip" {
                    XCTAssertThrowsError(try E2StructuralEvidence.requireOutputDraws(source, bad,
                        selected: ["flatten-square", "flatten-field"]), change)
                } else {
                    XCTAssertNoThrow(try E2StructuralEvidence.requireOutputDraws(source, bad,
                        selected: ["flatten-square", "flatten-field"]))
                }
                // A positive-area partial clip can pass the invocation/Rect
                // predicate. Exact full-render equality must still detect it.
            }
        }
    }

    /// Tests-first reproductions: a matching Tj and an inside origin do not
    /// prove that any glyph of the current value contributes visible paint.
    func testFollowupInsideOriginButUnpaintedGlyphsRefuseDirectAndFoundation() async throws {
        for variant in ["origin-clip", "leading-spaces-clip", "leading-spaces-bbox", "tiny-font", "tiny-matrix"] {
            let source = E2PlatformPDF.followupTextExtentInput(variant)
            let references = try await work { () throws -> (Data, Data) in
                let value = try XCTUnwrap(E2PlatformAudit(source).text("flatten-field", "V"))
                XCTAssertFalse(value.isEmpty)
                let audit = try E2PlatformAudit(source)
                var format = CGPDFDataFormat.raw
                let bytes = try XCTUnwrap(CGPDFStreamCopyData(E2StructuralEvidence.normalAppearance(audit, "flatten-field"), &format)) as Data
                XCTAssertEqual(format, .raw)
                XCTAssertTrue(try XCTUnwrap(String(data: bytes, encoding: .utf8)).contains("(\(value)) Tj"))
                return (try E2StoredAPReference.build(source, selected: ["flatten-field"]),
                    try E2StoredAPReference.build(E2PlatformPDF.followupTextExtentInput(variant, blank: true), selected: ["flatten-field"]))
            }
            retain(source, name: "T017-text-extent-\(variant)-source")
            retain(references.0, name: "T017-text-extent-\(variant)-stored-AP")
            retain(references.1, name: "T017-text-extent-\(variant)-blank-control")
            try await work {
                XCTAssertEqual(try E2PlatformPDF.visible(references.0, page: 0), try E2PlatformPDF.visible(references.1, page: 0),
                    "\(variant): nonempty matching value paints no pixels at the existing oracle's rendering environment")
            }
            try await requireContractRefusal(source, gate: "stale-appearance")
        }
    }

    func testFollowupInsideOriginButPartlyClippedValueRefusesDirectAndFoundation() async throws {
        let source = E2PlatformPDF.followupTextExtentInput("partial-clip")
        let references = try await work { () throws -> (Data, Data, Data) in
            (try E2StoredAPReference.build(source, selected: ["flatten-field"]),
             try E2StoredAPReference.build(E2PlatformPDF.followupTextExtentInput("partial-clip", blank: true), selected: ["flatten-field"]),
             try E2StoredAPReference.build(E2PlatformPDF.followupTextExtentInput("partial-clip", unclipped: true), selected: ["flatten-field"]))
        }
        retain(source, name: "T017-text-extent-partial-source")
        retain(references.0, name: "T017-text-extent-partial-stored-AP")
        retain(references.1, name: "T017-text-extent-partial-blank-control")
        retain(references.2, name: "T017-text-extent-partial-unclipped-control")
        try await work {
            let actual = try E2PlatformPDF.visible(references.0, page: 0)
            XCTAssertNotEqual(actual, try E2PlatformPDF.visible(references.1, page: 0), "Some current-value glyphs remain visible")
            XCTAssertNotEqual(actual, try E2PlatformPDF.visible(references.2, page: 0), "The complete current value is not painted")
        }
        try await requireContractRefusal(source, gate: "stale-appearance")
    }

    // Proposed 288 PPI calibration. These are acceptance obligations, not an
    // execution receipt. Existing visibility/fidelity methods remain unchanged.
    func testMeasuredVisibilityHelveticaOrdinaryCalibrationDirectAndFoundation() async throws {
        for value in ["FIXED VALUE", "   FIXED VALUE", "!\"#$%&*+,-./0123456789",
                      ":;<=>?@ABCDEFGHIJKLMN", "OPQRSTUVWXYZ[]^_", "abcdefghijklmnopqrstuvwxyz{|}~"] {
            for encoding in ["", "/Encoding /WinAnsiEncoding"] {
                try await requireReviewPositive(E2PlatformPDF.measuredVisibilityInput(value: value, encoding: encoding))
            }
        }
        try await requireReviewPositive(E2PlatformPDF.measuredVisibilityInput(variant: "leading-visible"))
        // Preserve the pre-existing successive-Tj positive, including advances.
        try await requireReviewPositive(E2PlatformPDF.contractInput(kind: "runs"))
    }

    func testMeasuredVisibilityExactFontAndEncodingDomainRefusesDirectAndFoundation() async throws {
        // Deliberately only Helvetica is declared for this candidate. No alias,
        // subset, other Standard-14 face, custom metrics or encoding fallback.
        for font in ["Arial", "ABCDEF+Helvetica", "Helvetica-Bold", "Helvetica-Oblique",
                     "Helvetica-BoldOblique", "Times-Roman", "Times-Bold", "Times-Italic",
                     "Times-BoldItalic", "Courier", "Courier-Bold", "Courier-Oblique",
                     "Courier-BoldOblique", "Symbol", "ZapfDingbats"] {
            try await requireContractRefusal(E2PlatformPDF.measuredVisibilityInput(font: font), gate: "stale-appearance")
        }
        for encoding in ["/Encoding /MacRomanEncoding", "/Encoding /StandardEncoding",
                         "/Encoding << /BaseEncoding /WinAnsiEncoding /Differences [65 /Z] >>",
                         "/Widths [600] /FirstChar 65 /LastChar 65",
                         "/FontDescriptor << /Type /FontDescriptor /FontName /Helvetica >>",
                         "/FontMatrix [2 0 0 2 0 0]"] {
            try await requireContractRefusal(E2PlatformPDF.measuredVisibilityInput(encoding: encoding), gate: "stale-appearance")
        }
    }

    func testMeasuredVisibilityPartialAndHiddenCalibrationAt288PPI() async throws {
        try await work {
            let blank = try E2PlatformPDF.measuredVisibilityRaster288(value: "")
            let whole = try E2PlatformPDF.measuredVisibilityRaster288(value: "FIXED VALUE")
            let partial = try E2PlatformPDF.measuredVisibilityRaster288(value: "FIXED VALUE", variant: "partial")
            let hidden = try E2PlatformPDF.measuredVisibilityRaster288(value: "FIXED VALUE", variant: "hidden")
            XCTAssertNotEqual(whole, blank)
            XCTAssertNotEqual(partial, blank, "Positive-area partial paint must not qualify a whole value")
            XCTAssertNotEqual(partial, whole)
            XCTAssertEqual(hidden, blank)
        }
        for variant in ["partial", "hidden", "invisible", "white", "near-white", "leading-outside"] {
            try await requireContractRefusal(E2PlatformPDF.measuredVisibilityInput(variant: variant), gate: "stale-appearance")
        }
    }

    func testMeasuredVisibilityEveryNonspaceGlyphHasOpaqueNonwhiteSampleAt288PPI() async throws {
        // Test each admitted character independently so neighbouring glyphs
        // cannot supply its required opaque sample. One pixel is 1/4 pt square.
        for byte in UInt8(33)...UInt8(126) where ![39, 40, 41, 92, 96].contains(Int(byte)) {
            let value = String(UnicodeScalar(byte))
            try await work {
                let pixels = [UInt8](try E2PlatformPDF.measuredVisibilityRaster288(value: value))
                XCTAssertTrue(stride(from: 0, to: pixels.count, by: 4).contains {
                    pixels[$0 + 3] == 255 && (pixels[$0] < 255 || pixels[$0 + 1] < 255 || pixels[$0 + 2] < 255)
                }, "Helvetica ASCII \(byte): declared minimum is one fully opaque nonwhite sample")
            }
        }
    }

    func testMeasuredVisibilityTinyAndOverCapRefuseWithoutDownsamplingDirectAndFoundation() async throws {
        for variant in ["tiny", "tiny-matrix", "max-font", "canvas-cap", "glyph-cap", "spaces-only"] {
            try await requireContractRefusal(E2PlatformPDF.measuredVisibilityInput(variant: variant), gate: "stale-appearance")
        }
    }

    func testFollowupCyclicActionSemanticEvidenceDetectsLossAndAliases() async throws {
        try await work {
            let source = try E2PlatformPDF.followupActionEvidenceInput()
            let audit = try E2PlatformAudit(source)
            // A real Page/Annots cycle, Parent/Kids cycle and multiple aliases
            // are reachable from the action's field target. No producer needed.
            let expected = try E2StructuralEvidence.semanticAnnotation(audit, "keep-link")
            XCTAssertFalse(expected.isEmpty)
            XCTAssertEqual(expected, try E2StructuralEvidence.semanticAnnotation(E2PlatformAudit(source), "keep-link"))
            XCTAssertEqual(expected, try E2StructuralEvidence.semanticAnnotation(
                E2PlatformAudit(E2PlatformPDF.followupActionEvidenceInput("renumber")), "keep-link"),
                "Document-local graph IDs must be independent of PDF object numbers")
            for change in ["target", "action-key", "action-dictionary", "field-key", "parent-key", "page-target",
                           "stream-byte", "stream-key", "dictionary-alias", "array-alias", "stream-alias"] {
                XCTAssertNotEqual(expected, try E2StructuralEvidence.semanticAnnotation(
                    E2PlatformAudit(E2PlatformPDF.followupActionEvidenceInput(change)), "keep-link"), change)
            }
        }
        // The exotic incoming/self cycles qualify this independent oracle only.
        // CGInventory deliberately refuses active-container re-entry; the
        // separately named positive keeps its real admitted field/page cycles.
    }

    func testFollowupAdmittedActionAliasesPreservedDirectAndFoundation() async throws {
        try await requireReviewPositive(E2PlatformPDF.followupActionEvidenceInput(admitted: true))
        let exotic = try E2PlatformPDF.followupActionEvidenceInput()
        let mode = try XCTUnwrap(FoundationQualificationMode(rawValue: "platformSelectedFlatten"))
        try await withFiles(exotic) { files, client in
            client.armFoundationForQualification(mode)
            let reply = try await client.execute(files.request(), credential: nil, sources: [files.source], stages: [files.stage])
            XCTAssertEqual(reply.error?.code, .unsupportedContent,
                "The unchanged native inventory rejects arbitrary active-container cycles")
            XCTAssertFalse(try XCTUnwrap(client.lastFoundationObservationForQualification).wrote)
            try await requireRefusal(files, client, reply)
        }
    }

    func testReviewAliasedReplacementArraysAndSelectedActionReferenceRefuse() async throws {
        for variant in ["alias-annots", "alias-fields", "alias-kids", "selected-action"] {
            try await requireContractRefusal(E2PlatformPDF.reviewInput(variant), gate: "incoming-selected-reference")
        }
    }

    func testReviewAdmittedUnselectedResetFormActionPreserved() async throws {
        try await requireReviewPositive(E2PlatformPDF.reviewInput("unselected-action"))
    }

    func testReviewInactiveRadioPositiveAndOwnStateOffRefusal() async throws {
        try await requireReviewPositive(E2PlatformPDF.reviewInput("inactive-radio"))
        for variant in ["stale-radio", "stale-radio-on"] {
            try await requireContractRefusal(E2PlatformPDF.reviewInput(variant), gate: "stale-appearance")
        }
    }

    func testReviewRawPreflightDuplicateOffsetAndHeaderMismatchRefuse() async throws {
        for variant in ["duplicate-offset", "header-object", "header-generation"] {
            try await requireContractRefusal(E2PlatformPDF.reviewScanInput(variant), gate: "strict-parser-refusal")
        }
    }

    func testReviewRawPreflightAggregateScanBudgetRefuses() async throws {
        try await requireReviewLimit(E2PlatformPDF.reviewScanInput("scan-budget"), gate: "source-scan-limit")
    }

    func testReviewBoundedFlatePageAppearanceAndAggregatePageRefuse() async throws {
        for (variant, gate) in [("flate-page", "content-limit"), ("flate-appearance", "memory-limit"),
                                ("flate-page-array", "content-limit")] {
            let source = E2PlatformPDF.reviewInput(variant)
            XCTAssertLessThan(source.count, 256 * 1024, "A small compressed source must hit the decoded limit")
            try await requireReviewLimit(source, gate: gate)
        }
    }

    func testReviewOracleRejectsHiddenOriginalAndVisibleSubstitute() async throws {
        try await work {
            let source = E2PlatformPDF.reviewInput("visible")
            for variant in ["hidden-form", "image-substitute", "inline-substitute"] {
                let output = E2PlatformPDF.reviewOracleForgery(variant)
                if variant == "hidden-form" {
                    let reference = try E2StoredAPReference.build(source, selected: ["flatten-square", "flatten-field"])
                    XCTAssertEqual(try E2PlatformPDF.visible(reference, page: 0), try E2PlatformPDF.visible(output, page: 0),
                        "The forged visible substitute meets the old pixel obligation")
                    let before = try E2PlatformAudit(source), after = try E2PlatformAudit(output)
                    let draws = try E2DrawnStoredForms.forms(XCTUnwrap(after.document.page(at: 1)))
                    for id in ["flatten-square", "flatten-field"] {
                        let evidence = try E2StructuralEvidence.semanticStream(E2StructuralEvidence.normalAppearance(before, id))
                        let rect = try before.rect(id)
                        XCTAssertTrue(draws.contains { $0.evidence == evidence && $0.rect == rect && $0.emptyClip },
                            "The hidden original meets the old structural obligation")
                    }
                }
                // This throwing predicate is also required by requireStoredFlatten.
                // Testing it avoids deliberately emitting a failing XCTest assertion.
                XCTAssertThrowsError(try E2StructuralEvidence.requireOutputDraws(source, output,
                    selected: ["flatten-square", "flatten-field"]), variant)
            }
        }
    }

    // Tests-first opacity counterexamples. The original APs remain byte-exact;
    // only their invocation state changes. The visible substitute is different
    // structural evidence, as in the retained empty-clip negative above.
    func testReviewOracleRejectsTransparentOriginalAndVisibleSubstitute() async throws {
        try await work {
            let source = E2PlatformPDF.reviewInput("visible")
            let output = E2PlatformPDF.opacityOracleCandidate(state: "/ca 0 /CA 0")
            let reference = try E2StoredAPReference.build(source, selected: ["flatten-square", "flatten-field"])
            try E2PlatformPDF.requireOpacityOriginals(source, output, placement: "page")
            XCTAssertEqual(try E2PlatformPDF.visible(reference, page: 0), try E2PlatformPDF.visible(output, page: 0),
                "Q restores opaque paint before the structurally different visible substitute; pixels alone cannot reject this forgery")
            XCTAssertThrowsError(try E2StructuralEvidence.requireOutputDraws(source, output,
                selected: ["flatten-square", "flatten-field"]), "Zero-alpha originals must not satisfy the exact drawn-AP obligation")
        }
    }

    func testReviewOracleRejectsFillAndStrokeOpacitySeparately() async throws {
        try await work {
            let source = E2PlatformPDF.reviewInput("visible")
            for state in ["/ca 0 /CA 1", "/ca 1 /CA 0"] {
                let output = E2PlatformPDF.opacityOracleCandidate(state: state)
                try E2PlatformPDF.requireOpacityOriginals(source, output, placement: "page")
                // No pixel-equivalence claim for these mixed fill/stroke cases.
                XCTAssertThrowsError(try E2StructuralEvidence.requireOutputDraws(source, output,
                    selected: ["flatten-square", "flatten-field"]), state)
            }
        }
    }

    func testReviewOracleRejectsNestedOpacityDespiteRestoredVisibleSubstitute() async throws {
        try await work {
            let source = E2PlatformPDF.reviewInput("visible")
            let reference = try E2StoredAPReference.build(source, selected: ["flatten-square", "flatten-field"])
            for placement in ["inherited", "nested"] {
                let output = E2PlatformPDF.opacityOracleCandidate(state: "/ca 0 /CA 0", placement: placement)
                try E2PlatformPDF.requireOpacityOriginals(source, output, placement: placement)
                XCTAssertEqual(try E2PlatformPDF.visible(reference, page: 0), try E2PlatformPDF.visible(output, page: 0),
                    "\(placement): originals inherit page alpha or execute a Form-local gs; q/Q keeps the later substitute visible")
                XCTAssertThrowsError(try E2StructuralEvidence.requireOutputDraws(source, output,
                    selected: ["flatten-square", "flatten-field"]), placement)
            }
        }
    }

    func testReviewOracleAcceptsStrictIdentityGraphicsStatesAtPageAndNestedForms() async throws {
        try await work {
            let source = E2PlatformPDF.reviewInput("visible")
            let reference = try E2StoredAPReference.build(source, selected: ["flatten-square", "flatten-field"])
            let expected = try E2PlatformPDF.visible(reference, page: 0)
            for state in ["", "/Type /ExtGState", "/ca 1", "/CA 1", "/BM /Normal", "/SMask /None",
                          "/Type /ExtGState /ca 1 /CA 1 /BM /Normal /SMask /None"] {
                for placement in ["page", "inherited", "nested"] {
                    // FXE1 models PDFium's ordinary identity ExtGState. These
                    // controls invoke only the originals, with no substitute.
                    let output = E2PlatformPDF.opacityOracleCandidate(state: state, placement: placement, substitute: false)
                    try E2PlatformPDF.requireOpacityOriginals(source, output, placement: placement)
                    XCTAssertEqual(expected, try E2PlatformPDF.visible(output, page: 0), "\(state), \(placement)")
                    try E2StructuralEvidence.requireStoredFlatten(source, output)
                }
            }
        }
    }

    func testReviewOracleRefusesUnsupportedOrMistypedGraphicsStates() async throws {
        try await work {
            let source = E2PlatformPDF.reviewInput("visible")
            for state in ["/ca 0.5", "/CA 0.5", "/BM /Multiply", "/BM [/Normal]",
                          "/SMask << /S /Alpha /G 23 0 R >>", "/SMask /Unsupported",
                          "/AIS true", "/TK false", "/ca (1)", "/CA (1)", "/Type /Other", "/LDUPdfUnknown true"] {
                for placement in ["page", "nested"] {
                    let output = E2PlatformPDF.opacityOracleCandidate(state: state, placement: placement, substitute: false)
                    XCTAssertThrowsError(try E2StructuralEvidence.requireOutputDraws(source, output,
                        selected: ["flatten-square", "flatten-field"]), "\(state), \(placement)")
                }
            }
        }
    }

    // Tests-first OC/visibility controls. No pixel assertion is inferred from
    // optional-content metadata: the parent's native consumer behavior is unknown.
    func testReviewOracleRejectsOptionalContentWrappersWithExactOriginals() async throws {
        try await work {
            let source = E2PlatformPDF.reviewInput("visible")
            for variant in ["oc", "ocmd"] {
                for nested in [false, true] {
                    let output = E2PlatformPDF.visibilityOracleCandidate(variant, nested: nested)
                    try E2PlatformPDF.requireVisibilityOriginals(source, output, nested: nested)
                    // Scan directly as well: a catalog-only refusal must not mask
                    // a missing invoked-Form /OC guard at either recursion depth.
                    let after = try E2PlatformAudit(output)
                    XCTAssertThrowsError(try E2DrawnStoredForms.inspect(XCTUnwrap(after.document.page(at: 1)))) { error in
                        XCTAssertEqual((error as? OperationError)?.code, .verificationFailed)
                    }
                    XCTAssertThrowsError(try E2StructuralEvidence.requireOutputDraws(source, output,
                        selected: ["flatten-square", "flatten-field"]), "\(variant), nested=\(nested)") { error in
                        XCTAssertEqual((error as? OperationError)?.code, .verificationFailed)
                    }
                }
            }
        }
    }

    func testReviewOracleRejectsMarkedOptionalContentAtPageAndNestedScopes() async throws {
        try await work {
            let source = E2PlatformPDF.reviewInput("visible")
            for variant in ["marked-resource", "marked-inline"] {
                for nested in [false, true] {
                    let output = E2PlatformPDF.visibilityOracleCandidate(variant, nested: nested)
                    try E2PlatformPDF.requireVisibilityOriginals(source, output, nested: nested)
                    let after = try E2PlatformAudit(output)
                    // Isolate BDC handling from the independent catalog gate.
                    XCTAssertThrowsError(try E2DrawnStoredForms.inspect(XCTUnwrap(after.document.page(at: 1)))) { error in
                        XCTAssertEqual((error as? OperationError)?.code, .verificationFailed)
                    }
                    XCTAssertThrowsError(try E2StructuralEvidence.requireOutputDraws(source, output,
                        selected: ["flatten-square", "flatten-field"])) { error in
                        XCTAssertEqual((error as? OperationError)?.code, .verificationFailed)
                    }
                }
            }
        }
    }

    func testReviewOracleRefusesCatalogOptionalContentEvenWithoutMarkedDraws() async throws {
        try await work {
            let source = E2PlatformPDF.reviewInput("visible")
            let output = E2PlatformPDF.visibilityOracleCandidate("catalog", substitute: false)
            try E2PlatformPDF.requireVisibilityOriginals(source, output, nested: false)
            // An unused registered OCG is a bounded-domain refusal, not proof
            // of hidden pixels. Exercise both output and source catalog guards.
            XCTAssertThrowsError(try E2StructuralEvidence.requireOutputDraws(source, output,
                selected: ["flatten-square", "flatten-field"])) { error in
                XCTAssertEqual((error as? OperationError)?.code, .verificationFailed)
            }
            XCTAssertThrowsError(try E2StructuralEvidence.requireOutputDraws(output, output, selected: [])) { error in
                XCTAssertEqual((error as? OperationError)?.code, .verificationFailed)
            }
        }
    }

    func testReviewOracleRefusesUnsupportedFormVisibilityDictionaries() async throws {
        try await work {
            let source = E2PlatformPDF.reviewInput("visible")
            for variant in ["group", "reference", "unknown-form"] {
                for nested in [false, true] {
                    let output = E2PlatformPDF.visibilityOracleCandidate(variant, nested: nested, substitute: false)
                    try E2PlatformPDF.requireVisibilityOriginals(source, output, nested: nested)
                    let after = try E2PlatformAudit(output)
                    XCTAssertThrowsError(try E2DrawnStoredForms.inspect(XCTUnwrap(after.document.page(at: 1))),
                        "\(variant), nested=\(nested)") { error in
                        XCTAssertEqual((error as? OperationError)?.code, .verificationFailed)
                    }
                }
            }
        }
    }

    func testReviewOracleRefusesInvokedImageVisibilityDictionaries() async throws {
        try await work {
            let source = E2PlatformPDF.reviewInput("visible")
            for variant in ["image-oc", "image-mask", "image-soft-mask", "image-stencil"] {
                for nested in [false, true] {
                    let output = E2PlatformPDF.visibilityOracleCandidate(variant, nested: nested, substitute: false)
                    try E2PlatformPDF.requireVisibilityOriginals(source, output, nested: nested)
                    let after = try E2PlatformAudit(output)
                    // Direct scan pins the image guard. requireOutputDraws would
                    // independently reject this added image via noNew inventory.
                    XCTAssertThrowsError(try E2DrawnStoredForms.inspect(XCTUnwrap(after.document.page(at: 1))),
                        "\(variant), nested=\(nested)") { error in
                        XCTAssertEqual((error as? OperationError)?.code, .verificationFailed)
                    }
                }
            }
        }
    }

    func testReviewOracleRefusesPropertyListsAndUnknownMarkedTags() async throws {
        try await work {
            let source = E2PlatformPDF.reviewInput("visible")
            for variant in ["property-list", "unknown-bmc"] {
                for nested in [false, true] {
                    let output = E2PlatformPDF.visibilityOracleCandidate(variant, nested: nested, substitute: false)
                    try E2PlatformPDF.requireVisibilityOriginals(source, output, nested: nested)
                    XCTAssertThrowsError(try E2StructuralEvidence.requireOutputDraws(source, output,
                        selected: ["flatten-square", "flatten-field"]), "\(variant), nested=\(nested)") { error in
                        XCTAssertEqual((error as? OperationError)?.code, .verificationFailed)
                    }
                }
            }
        }
    }

    func testReviewOracleAcceptsOrdinaryOpaqueFormsAndSafeArtifacts() async throws {
        try await work {
            let source = E2PlatformPDF.reviewInput("visible")
            for variant in ["ordinary", "artifact"] {
                for nested in [false, true] {
                    let output = E2PlatformPDF.visibilityOracleCandidate(variant, nested: nested, substitute: false)
                    try E2PlatformPDF.requireVisibilityOriginals(source, output, nested: nested)
                    try E2StructuralEvidence.requireStoredFlatten(source, output)
                }
            }
        }
    }

    func testReviewOracleAcceptsOrdinaryImageInventory() async throws {
        try await work {
            let source = E2PlatformPDF.reviewInput("visible")
            for nested in [false, true] {
                let output = E2PlatformPDF.visibilityOracleCandidate("image", nested: nested, substitute: false)
                try E2PlatformPDF.requireVisibilityOriginals(source, output, nested: nested)
                let after = try E2PlatformAudit(output)
                let scan = try E2DrawnStoredForms.inspect(XCTUnwrap(after.document.page(at: 1)))
                XCTAssertEqual(scan.images.count, 1)
                // Inventory support only; adding an image is still forbidden by
                // requireOutputDraws and is never a flatten qualification PASS.
                XCTAssertThrowsError(try E2StructuralEvidence.requireOutputDraws(source, output,
                    selected: ["flatten-square", "flatten-field"])) { error in
                    XCTAssertEqual((error as? OperationError)?.code, .verificationFailed)
                }
            }
        }
    }

    private func requireReviewPositive(_ source: Data) async throws {
        try await work {
            let prepared = try PDFKitSelectedAppearanceProbe.prepare(source, selection: .init(pageIndex: 0,
                annotationNames: ["flatten-square", "flatten-field"], acknowledgedLossOfEditability: true))
            try E2StructuralEvidence.requireStoredFlatten(source, prepared.candidatePDF)
            try E2PlatformAudit.untouched(source, prepared.candidatePDF)
            try E2StructuralEvidence.requireReviewSurvivors(source, prepared.candidatePDF)
        }
        let mode = try XCTUnwrap(FoundationQualificationMode(rawValue: "platformSelectedFlatten"))
        try await withFiles(source) { files, client in
            client.armFoundationForQualification(mode)
            let reply = try await client.execute(files.request(), credential: nil, sources: [files.source], stages: [files.stage])
            XCTAssertNil(reply.error); XCTAssertNotNil(reply.stage); XCTAssertNotNil(reply.cleanup)
            XCTAssertTrue(try XCTUnwrap(client.lastFoundationObservationForQualification).wrote)
            XCTAssertTrue(client.foundationDrained)
            let output = try await files.readStage(), original = try await files.readSource()
            XCTAssertEqual(original, source)
            try await work {
                try E2StructuralEvidence.requireStoredFlatten(source, output)
                try E2PlatformAudit.untouched(source, output)
                try E2StructuralEvidence.requireReviewSurvivors(source, output)
            }
        }
    }

    private func requireReviewLimit(_ source: Data, gate: String) async throws {
        try await work {
            XCTAssertThrowsError(try StructuralPDFAdapter.prepare(source, pageIndex: 0,
                annotationIDs: ["flatten-square", "flatten-field"])) { error in
                let native = error as NSError
                XCTAssertEqual(native.domain, "LDUPdf.Stage"); XCTAssertEqual(native.code, 2)
                XCTAssertEqual(native.userInfo["LDUPdfStructuralGate"] as? String, gate)
            }
            var composed = false
            XCTAssertThrowsError(try PDFKitSelectedAppearanceProbe.flatten(source, selection: .init(pageIndex: 0,
                annotationNames: ["flatten-square", "flatten-field"], acknowledgedLossOfEditability: true)) { _ in
                composed = true; throw PDFKitSelectedAppearanceProbe.Failure.verificationFailed
            }) { error in XCTAssertEqual(error as? PDFKitSelectedAppearanceProbe.Failure, .resourceLimit) }
            XCTAssertFalse(composed)
        }
        let mode = try XCTUnwrap(FoundationQualificationMode(rawValue: "platformSelectedFlatten"))
        try await withFiles(source) { files, client in
            client.armFoundationForQualification(mode)
            let reply = try await client.execute(files.request(), credential: nil, sources: [files.source], stages: [files.stage])
            XCTAssertEqual(reply.error?.code, .resourceLimit)
            XCTAssertFalse(try XCTUnwrap(client.lastFoundationObservationForQualification).wrote)
            try await requireRefusal(files, client, reply)
        }
    }

    private func requireContractRefusal(_ source: Data, gate: String) async throws {
        try await work {
            let original = source
            // The native NSError already exposes the constant gate. Use the
            // existing lane adapter directly; do not add state or wire fields.
            XCTAssertThrowsError(try StructuralPDFAdapter.prepare(source, pageIndex: 0,
                annotationIDs: ["flatten-square", "flatten-field"])) { error in
                let native = error as NSError
                XCTAssertEqual(native.domain, "LDUPdf.Stage"); XCTAssertEqual(native.code, 5)
                XCTAssertEqual(native.userInfo["LDUPdfStructuralGate"] as? String, gate)
            }
            var composed = false
            XCTAssertThrowsError(try PDFKitSelectedAppearanceProbe.flatten(source, selection: .init(pageIndex: 0,
                annotationNames: ["flatten-square", "flatten-field"], acknowledgedLossOfEditability: true)) { _ in
                composed = true
                throw PDFKitSelectedAppearanceProbe.Failure.verificationFailed
            }) { error in
                XCTAssertEqual(error as? PDFKitSelectedAppearanceProbe.Failure, .unsupportedContent)
            }
            XCTAssertFalse(composed); XCTAssertEqual(source, original)
        }
        let mode = try XCTUnwrap(FoundationQualificationMode(rawValue: "platformSelectedFlatten"))
        try await withFiles(source) { files, client in
            client.armFoundationForQualification(mode)
            let reply = try await client.execute(files.request(), credential: nil, sources: [files.source], stages: [files.stage])
            XCTAssertEqual(reply.error?.code, .unsupportedContent)
            XCTAssertFalse(try XCTUnwrap(client.lastFoundationObservationForQualification).wrote)
            try await requireRefusal(files, client, reply)
        }
    }

    private func annotations(_ path: E2PlatformPath) async throws {
        let seed = try await work { try E2PlatformPDF.seed() }
        let created = try await work { try E2PlatformPDF.edit(seed) { document in
            let page = try XCTUnwrap(document.page(at: 0))
            let square = E2PlatformPDF.annotation("selected-square", .square, CGRect(x: 25, y: 40, width: 60, height: 35))
            square.color = .red; square.interiorColor = .yellow; square.contents = "shape-created"
            let text = E2PlatformPDF.annotation("selected-text", .freeText, CGRect(x: 20, y: 95, width: 150, height: 30))
            text.contents = "E2 CREATED"; text.font = .systemFont(ofSize: 13); text.fontColor = .black
            let ink = E2PlatformPDF.annotation("selected-ink", .ink, CGRect(x: 200, y: 40, width: 60, height: 35))
            let stroke = NSBezierPath(); stroke.move(to: CGPoint(x: 2, y: 2)); stroke.line(to: CGPoint(x: 50, y: 25))
            ink.add(stroke); ink.color = .blue
            for annotation in [square, text, ink] { page.addAnnotation(annotation) }
        } }
        let first = try await roundTrip(created, path: path)
        try await work {
            try E2PlatformAudit.untouched(seed, first)
            let audit = try E2PlatformAudit(first)
            for id in ["selected-square", "selected-text", "selected-ink"] { try audit.requireAppearance(id) }
            XCTAssertEqual(try audit.text("selected-text", "Contents"), "E2 CREATED")
        }
        let edited = try await work { try E2PlatformPDF.edit(first) { document in
            let square = try E2PlatformPDF.find(document, "selected-square")
            square.removeValue(forAnnotationKey: .appearanceDictionary)
            square.color = .blue; square.interiorColor = .green
            square.bounds = CGRect(x: 30, y: 45, width: 65, height: 35); square.contents = "shape-edited"
            let text = try E2PlatformPDF.find(document, "selected-text")
            text.removeValue(forAnnotationKey: .appearanceDictionary); text.contents = "E2 EDITED"
        } }
        let final = try await roundTrip(edited, path: path)
        try await work {
            try E2PlatformAudit.untouched(first, final)
            let a = try E2PlatformAudit(first), b = try E2PlatformAudit(final)
            XCTAssertEqual(try b.text("selected-text", "Contents"), "E2 EDITED")
            XCTAssertEqual(try b.text("selected-square", "Contents"), "shape-edited")
            XCTAssertEqual(try b.rect("selected-square"), [30, 45, 95, 80])
            XCTAssertNotEqual(try a.appearance("selected-square"), try b.appearance("selected-square"))
            XCTAssertNotEqual(try a.appearance("selected-text"), try b.appearance("selected-text"))
            XCTAssertNotEqual(try E2PlatformPDF.visible(first, page: 0), try E2PlatformPDF.visible(final, page: 0))
            try b.requireAppearance("selected-square"); try b.requireAppearance("selected-text")
        }
    }

    private func replies(_ path: E2PlatformPath) async throws {
        let seed = try await work { try E2PlatformPDF.seed() }
        let authored = try await work { try E2PlatformPDF.edit(seed) { document in
            let page = try XCTUnwrap(document.page(at: 0))
            let parent = E2PlatformPDF.annotation("thread-parent", .text, CGRect(x: 20, y: 40, width: 20, height: 20))
            parent.contents = "parent comment"; parent.userName = "Synthetic reviewer"
            let popup = E2PlatformPDF.annotation("thread-popup", .popup, CGRect(x: 45, y: 40, width: 120, height: 80))
            parent.popup = popup
            XCTAssertTrue(popup.setValue(parent, forAnnotationKey: .parent), "Popup must retain its actual Parent reference")
            let reply = E2PlatformPDF.annotation("thread-reply", .text, CGRect(x: 180, y: 40, width: 20, height: 20))
            reply.contents = "first reply"
            XCTAssertTrue(reply.setValue(parent, forAnnotationKey: PDFAnnotationKey(rawValue: "/IRT")),
                "PDFKit's acceptance of a real IRT reference is a qualification gate, not assumed")
            for annotation in [parent, popup, reply] { page.addAnnotation(annotation) }
        } }
        retain(authored, name: "T017-reply-authored")
        let first = try await roundTrip(authored, path: path)
        try await work { try E2PlatformAudit.untouched(seed, first); try E2PlatformAudit(first).requireThread(reply: "first reply") }
        let changed = try await work { try E2PlatformPDF.edit(first) { document in
            try E2PlatformPDF.find(document, "thread-reply").contents = "edited reply"
        } }
        let final = try await roundTrip(changed, path: path)
        try await work { try E2PlatformAudit.untouched(first, final); try E2PlatformAudit(final).requireThread(reply: "edited reply") }
    }

    private func forms(_ path: E2PlatformPath) async throws {
        let seed = try await work { try E2PlatformPDF.seed() }
        let authored = try await work { try E2PlatformPDF.edit(seed) { document in
            let page = try XCTUnwrap(document.page(at: 0))
            let text = E2PlatformPDF.widget("new-text", .text, CGRect(x: 20, y: 40, width: 120, height: 25))
            text.widgetStringValue = "before"; text.widgetDefaultStringValue = "default"
            text.font = .systemFont(ofSize: 12); text.fontColor = .black
            let check = E2PlatformPDF.widget("new-check", .button, CGRect(x: 160, y: 40, width: 20, height: 20))
            check.widgetControlType = .checkBoxControl; check.buttonWidgetStateString = "Yes"; check.buttonWidgetState = .offState
            let choice = E2PlatformPDF.widget("new-choice", .choice, CGRect(x: 20, y: 90, width: 120, height: 40))
            choice.isListChoice = true; choice.choices = ["Alpha", "Beta"]; choice.values = ["a", "b"]
            choice.widgetStringValue = "a"
            for annotation in [text, check, choice] { page.addAnnotation(annotation) }
        } }
        retain(authored, name: "T017-forms-authored")
        let first = try await roundTrip(authored, path: path)
        try await work { try E2PlatformAudit.untouched(seed, first); try E2PlatformAudit(first).requireForms(changed: false) }
        let filled = try await work { try E2PlatformPDF.edit(first) { document in
            let text = try E2PlatformPDF.find(document, "new-text")
            text.widgetStringValue = "after value"; text.bounds = CGRect(x: 25, y: 45, width: 125, height: 25)
            try E2PlatformPDF.find(document, "new-check").buttonWidgetState = .onState
            try E2PlatformPDF.find(document, "new-choice").widgetStringValue = "b"
        } }
        let final = try await roundTrip(filled, path: path)
        try await work {
            try E2PlatformAudit.untouched(first, final); try E2PlatformAudit(final).requireForms(changed: true)
            let reopened = try XCTUnwrap(PDFDocument(data: final))
            XCTAssertEqual(try E2PlatformPDF.find(reopened, "new-text").widgetStringValue, "after value")
            XCTAssertEqual(try E2PlatformPDF.find(reopened, "new-check").buttonWidgetState, .onState)
            XCTAssertEqual(try E2PlatformPDF.find(reopened, "new-choice").widgetStringValue, "b")
        }
    }

    private func radios(_ path: E2PlatformPath) async throws {
        let seed = try await work { try E2PlatformPDF.seed() }
        let authored = try await work { try E2PlatformPDF.edit(seed) { document in
            let page = try XCTUnwrap(document.page(at: 0))
            for (index, value) in ["Alpha", "Beta"].enumerated() {
                let radio = E2PlatformPDF.widget("radio-\(index)", .button, CGRect(x: CGFloat(25 + index * 45), y: 50, width: 20, height: 20))
                radio.fieldName = "radio-group"; radio.widgetControlType = .radioButtonControl
                radio.buttonWidgetStateString = value; radio.radiosInUnison = false; radio.allowsToggleToOff = false
                radio.buttonWidgetState = index == 0 ? .onState : .offState; page.addAnnotation(radio)
            }
        } }
        retain(authored, name: "T017-radio-authored")
        let first = try await roundTrip(authored, path: path)
        try await work { try E2PlatformAudit.untouched(seed, first); try E2PlatformAudit(first).requireRadio(selected: "Alpha") }
        let changed = try await work { try E2PlatformPDF.edit(first) { document in
            try E2PlatformPDF.find(document, "radio-0").buttonWidgetState = .offState
            try E2PlatformPDF.find(document, "radio-1").buttonWidgetState = .onState
        } }
        let final = try await roundTrip(changed, path: path)
        try await work { try E2PlatformAudit.untouched(first, final); try E2PlatformAudit(final).requireRadio(selected: "Beta") }
    }

    private func signatureFields(_ path: E2PlatformPath) async throws {
        let seed = try await work { try E2PlatformPDF.seed() }
        let authored = try await work { try E2PlatformPDF.edit(seed) { document in
            let field = E2PlatformPDF.widget("unsigned-signature", .signature, CGRect(x: 20, y: 40, width: 140, height: 30))
            try XCTUnwrap(document.page(at: 0)).addAnnotation(field)
        } }
        retain(authored, name: "T017-signature-field-authored")
        let final = try await roundTrip(authored, path: path)
        try await work {
            try E2PlatformAudit.untouched(seed, final)
            let audit = try E2PlatformAudit(final), field = try audit.annotation("unsigned-signature")
            XCTAssertEqual(audit.name(field, "FT"), "Sig")
            XCTAssertFalse(audit.has(field, "V"), "An empty field must not manufacture a certificate signature")
            try audit.requireField(named: "unsigned-signature", type: "Sig")
        }
        // Both variants inspect their saved bytes with the existing signed policy.
        try await withFiles(final) { files, client in
            let reply = try await client.execute(files.request(.inspect), credential: nil, sources: [files.source], stages: [])
            XCTAssertNil(reply.error); XCTAssertEqual(reply.inspection?.signatureCount, 0)
            XCTAssertTrue(client.foundationDrained)
        }
    }

    private func flatten(_ path: E2PlatformPath, registeredField: Bool = false) async throws {
        let mode = try XCTUnwrap(FoundationQualificationMode(rawValue: "platformSelectedFlatten"),
            "Signed selected-appearance seam is not integrated")
        let input = try await work {
            if registeredField { return E2PlatformPDF.registeredFlattenInput() }
            return E2PlatformPDF.contractInput(kind: path == .pdfkit ? "runs" : "checkbox")
        }
        retain(input, name: "T017-flatten-input")
        if registeredField {
            try await work { try E2PlatformAudit(input).requireField(named: "flatten-field", type: "Tx") }
        }
        let before = try await roundTrip(input, path: path)
        let selected = PDFKitSelectedAppearanceProbe.Selection(pageIndex: 0,
            annotationNames: ["flatten-square", "flatten-field"], acknowledgedLossOfEditability: true)
        retain(before, name: "T017-flatten-before")
        if registeredField {
            // The prior gate used a page widget absent from AcroForm.Fields.
            // It cannot qualify removal of an actual registered form field.
            try await work { try E2PlatformAudit(before).requireField(named: "flatten-field", type: "Tx") }
        }
        let prepared = try await work { try PDFKitSelectedAppearanceProbe.prepare(before, selection: selected) }
        retain(prepared.basePDF, name: "T017-flatten-stripped")
        retain(prepared.overlayPDF, name: "T017-flatten-selected-vector-overlay")
        try await work {
            try E2PlatformAudit.untouched(before, prepared.basePDF)
            let a = try E2PlatformAudit(before), stripped = try E2PlatformAudit(prepared.basePDF)
            XCTAssertEqual(try a.basePixels(page: 0), try stripped.basePixels(page: 0), "Removing annotations must not redraw the base")
            XCTAssertNil(stripped.optionalAnnotation("flatten-square")); XCTAssertNil(stripped.optionalAnnotation("flatten-field"))
            XCTAssertFalse(try stripped.fieldNames().contains("flatten-field"), "No dangling selected field may remain in the form tree")
            try E2PlatformPDF.requireSelectedVectorOverlay(prepared.overlayPDF)
        }
        // Both flatten profiles invoke the actual worker helper. The .pdfkit
        // input path only omits an extra Foundation pre/post round trip; it no
        // longer claims a PDFKit-only implementation of the composition itself.
        var product = Data()
        try await withFiles(before) { files, client in
            client.armFoundationForQualification(mode)
            let reply = try await client.execute(files.request(), credential: nil, sources: [files.source], stages: [files.stage])
            product = try await files.readStage()
            retain(product, name: "T017-flatten-native-stage")
            if let observation = client.lastFoundationObservationForQualification, reply.error != nil {
                let attachment = XCTAttachment(string: String(describing: observation.diagnostics))
                attachment.name = "T017-flatten-diagnostics"; attachment.lifetime = .keepAlways; add(attachment)
            }
            XCTAssertNil(reply.error); let receipt = try XCTUnwrap(reply.stage)
            XCTAssertEqual(receipt.contentHash, E2PlatformPDF.hash(product)); XCTAssertEqual(receipt.byteCount, Int64(product.count))
            XCTAssertTrue(client.foundationDrained); XCTAssertNotNil(reply.cleanup)
            let original = try await files.readSource(); XCTAssertEqual(original, before)
        }
        let after = try await roundTrip(product, path: path)
        retain(after, name: "T017-flatten-final")
        try await work {
            let a = try E2PlatformAudit(before), b = try E2PlatformAudit(after)
            XCTAssertNil(b.optionalAnnotation("flatten-square")); XCTAssertNil(b.optionalAnnotation("flatten-field"))
            XCTAssertFalse(try b.fieldNames().contains("flatten-field"), "Flattened field must leave AcroForm too")
            try E2PlatformAudit.untouched(before, after)
            try E2StructuralEvidence.requireStoredFlatten(before, after)
            XCTAssertNotEqual(try a.basePixels(page: 0), try b.basePixels(page: 0), "Removal alone is not flattening")
            try a.requireBaseOutsideSelectionEquals(b, rectangles: [[20, 40, 80, 65], [20, 90, 140, 115]])
            let reopened = try XCTUnwrap(PDFDocument(data: after))
            XCTAssertTrue(reopened.page(at: 0)?.string?.contains("FIXED VALUE") == true,
                "Vector/text composition must not silently rasterize the selected text field")
        }
        // Actually edit the unselected survivor after flatten, then round-trip it.
        let refilled = try await work { try E2PlatformPDF.edit(after) { document in
            try E2PlatformPDF.find(document, "keep-field").widgetStringValue = "still interactive"
        } }
        let final = try await roundTrip(refilled, path: path)
        try await work { XCTAssertEqual(try E2PlatformAudit(final).text("keep-field", "V"), "still interactive") }
        try await work {
            XCTAssertThrowsError(try PDFKitSelectedAppearanceProbe.prepare(before, selection: .init(pageIndex: 0,
                annotationNames: selected.annotationNames, acknowledgedLossOfEditability: false))) { error in
                XCTAssertEqual(error as? PDFKitSelectedAppearanceProbe.Failure, .lossAcknowledgementRequired)
            }
            XCTAssertThrowsError(try PDFKitSelectedAppearanceProbe.prepare(before, selection: .init(pageIndex: 0,
                annotationNames: ["missing-id"], acknowledgedLossOfEditability: true)))
        }
    }

    func testSelectedPixelMaskUsesPDFCoordinatesAndRejectsUntargetedInk() async throws {
        try await work {
            let rectangles = [[20, 40, 80, 65], [20, 90, 140, 115]]
            let blank = try E2PlatformPDF.raster { _ in }
            let selected = try E2PlatformPDF.raster { context in
                context.setFillColor(CGColor(gray: 0, alpha: 1))
                context.fill(CGRect(x: 20, y: 40, width: 60, height: 25))
                context.fill(CGRect(x: 20, y: 90, width: 120, height: 25))
            }
            XCTAssertEqual(try E2PlatformPDF.outsideSelectedPixelDifferences(blank, selected, rectangles: rectangles), 0)
            let outside = try E2PlatformPDF.raster { context in
                context.setFillColor(CGColor(gray: 0, alpha: 1))
                context.fill(CGRect(x: 180, y: 180, width: 10, height: 10))
            }
            XCTAssertGreaterThan(try E2PlatformPDF.outsideSelectedPixelDifferences(blank, outside, rectangles: rectangles), 0)
        }
    }

    func testSelectedFlattenRefusalsBeforeComposition() async throws {
        try await work {
            let input = E2PlatformPDF.registeredFlattenInput()
            let consent = PDFKitSelectedAppearanceProbe.Selection(pageIndex: 0,
                annotationNames: ["flatten-square", "flatten-field"], acknowledgedLossOfEditability: false)
            XCTAssertThrowsError(try PDFKitSelectedAppearanceProbe.flatten(input, selection: consent) { _ in
                XCTFail("Consent refusal must precede native composition")
                throw PDFKitSelectedAppearanceProbe.Failure.verificationFailed
            }) { error in
                XCTAssertEqual(error as? PDFKitSelectedAppearanceProbe.Failure, .lossAcknowledgementRequired)
            }
            for (page, names) in [(0, ["missing-id"]), (0, ["flatten-square", "flatten-square"]), (-1, ["flatten-square"])] {
                XCTAssertThrowsError(try PDFKitSelectedAppearanceProbe.prepare(input, selection: .init(pageIndex: page,
                    annotationNames: names, acknowledgedLossOfEditability: true))) { error in
                    XCTAssertEqual(error as? PDFKitSelectedAppearanceProbe.Failure, .unsupportedContent)
                }
            }
            // Incoming IRT is independent of the selected parent's outgoing keys.
            XCTAssertThrowsError(try PDFKitSelectedAppearanceProbe.prepare(E2PlatformPDF.registeredFlattenInput(incomingReply: true),
                selection: .init(pageIndex: 0, annotationNames: ["flatten-square"], acknowledgedLossOfEditability: true))) { error in
                XCTAssertEqual(error as? PDFKitSelectedAppearanceProbe.Failure, .unsupportedContent)
            }
        }
    }

    private func existingTextFieldValue(_ path: E2PlatformPath) async throws {
        let input = try await work { try E2PlatformPDF.seed() }
        let filled = try await work { try E2PlatformPDF.edit(input) { document in
            try E2PlatformPDF.find(document, "keep-field").widgetStringValue = "EXISTING FILLED VALUE"
        } }
        let saved = try await roundTrip(filled, path: path)
        try await work {
            let before = try E2PlatformAudit(input), after = try E2PlatformAudit(saved)
            try after.requireField(named: "keep-field", type: "Tx")
            XCTAssertEqual(try after.text("keep-field", "V"), "EXISTING FILLED VALUE")
            XCTAssertEqual(try before.fieldNames(), try after.fieldNames(), "Value filling must not add/remove fields")
            XCTAssertEqual(try before.basePixels(page: 1), try after.basePixels(page: 1))
        }
    }

    private func protection(_ path: E2PlatformPath) async throws {
        let input = try await work { try E2PlatformPDF.protected(edit: true) }
        // Check fresh objects for every attempt; failed unlock cannot relock an open object.
        try await work { try E2PlatformPDF.requireProtection(input) }
        for password in [E2PlatformPDF.user, E2PlatformPDF.owner] {
            let output = try await roundTrip(input, path: path, password: password)
            try await work {
                try E2PlatformPDF.requireProtection(output)
                let credential = try EphemeralPDFCredential(password: password)
                try FoundationStageHostIO.compare(input, output, credential: credential, pages: 2)
                try E2PlatformAudit.untouched(input, output, password: password)
            }
            var originalBits: UInt32?
            for bytes in [input, output] {
                try await withFiles(bytes) { files, client in
                    for key in [E2PlatformPDF.user, E2PlatformPDF.owner] {
                        let reply = try await client.execute(files.request(.inspect), credential: EphemeralPDFCredential(password: key),
                            sources: [files.source], stages: [])
                        XCTAssertNil(reply.error)
                        let facts = try XCTUnwrap(reply.inspection)
                        XCTAssertEqual(facts.permissions.authenticatedRole, key == E2PlatformPDF.user ? .user : .owner)
                        XCTAssertTrue(facts.permissions.canEdit); XCTAssertFalse(facts.permissions.canCopy); XCTAssertFalse(facts.permissions.canPrint)
                        XCTAssertEqual(facts.authoredPermissions & (1 << 3), 1 << 3)
                        XCTAssertEqual(facts.authoredPermissions & ((1 << 2) | (1 << 4)), 0)
                        XCTAssertThrowsError(try facts.permissions.authorize(.copy)); XCTAssertThrowsError(try facts.permissions.authorize(.print))
                        if let originalBits { XCTAssertEqual(facts.authoredPermissions, originalBits) }
                        else { originalBits = facts.authoredPermissions }
                    }
                }
            }
        }
        // Wrong/missing credentials and owner edit-denial use actual signed dispatch,
        // also on PDFs just serialized by the PDFKit-only route.
        let denied = try await work { try E2PlatformPDF.protected(edit: false) }
        for bytes in [input, denied] {
            try await withFiles(bytes) { files, client in
                for (key, code) in [(Optional<String>.none, OperationErrorCode.passwordRequired), ("e2-wrong", .authenticationFailed)] {
                    let reply = try await client.execute(files.request(), credential: try key.map(EphemeralPDFCredential.init(password:)),
                        sources: [files.source], stages: [files.stage])
                    XCTAssertEqual(reply.error?.code, code); try await requireRefusal(files, client, reply)
                }
                if bytes == denied {
                    for key in [E2PlatformPDF.user, E2PlatformPDF.owner] {
                        let reply = try await client.execute(files.request(), credential: EphemeralPDFCredential(password: key),
                            sources: [files.source], stages: [files.stage])
                        XCTAssertEqual(reply.error?.code, .permissionDenied); try await requireRefusal(files, client, reply)
                    }
                }
            }
        }
    }

    func testPopulatedSignatureRequiresExactConsentAndDocMDPStillDenies() async throws {
        // A /Sig value with synthetic bytes establishes presence only, never validity.
        for pdfkitFirst in [false, true] {
            for mdp in [Optional<Int>.none, 1, 2, 3] {
                let raw = E2PlatformPDF.signed(docMDP: mdp)
                let input: Data
                if pdfkitFirst { input = try await work { try E2PlatformPDF.edit(raw) { _ in } } }
                else { input = raw }
                try await withFiles(input) { files, client in
                    let inspected = try await client.execute(files.request(.inspect), credential: nil, sources: [files.source], stages: [])
                    XCTAssertNil(inspected.error)
                    let facts = try XCTUnwrap(inspected.inspection)
                    XCTAssertEqual(facts.signatureCount, 1); XCTAssertEqual(facts.certificationPermissions, [UInt32(mdp ?? 0)])
                    let request = files.request()
                    let refused = try await client.execute(request, credential: nil, sources: [files.source], stages: [files.stage])
                    XCTAssertEqual(refused.error?.code, .fidelityRequiresReview); try await requireRefusal(files, client, refused)
                    let warning = try XCTUnwrap(PermissionAuthorizer.warning(for: .edit, request: request.transport.operation,
                        source: request.transport.sources[0], inspection: facts.policy))
                    let staleWarning = SignatureInvalidationWarning(request: warning.request,
                        input: RevisionBinding(revisionID: RevisionID(rawValue: UUID()), contentHash: warning.input.contentHash), action: .edit)
                    let stale = FoundationStageRequest(transport: request.transport, manifest: request.manifest, phase: .roundTrip,
                        consent: FoundationSignatureConsent(SignatureInvalidationConsent(acknowledging: staleWarning)))
                    XCTAssertThrowsError(try stale.validate()) { error in
                        XCTAssertEqual((error as? OperationError)?.code, .permissionDenied)
                    }
                    let accepted = FoundationStageRequest(transport: request.transport, manifest: request.manifest, phase: .roundTrip,
                        consent: FoundationSignatureConsent(SignatureInvalidationConsent(acknowledging: warning)))
                    let reply = try await client.execute(accepted, credential: nil, sources: [files.source], stages: [files.stage])
                    if mdp != nil {
                        XCTAssertEqual(reply.error?.code, .permissionDenied); try await requireRefusal(files, client, reply)
                    } else {
                        XCTAssertNil(reply.error); XCTAssertNotNil(reply.stage)
                        let output = try await files.readStage()
                        try await work { try FoundationStageHostIO.compare(input, output, credential: nil, pages: 2) }
                        try await withFiles(output) { saved, inspector in
                            let readback = try await inspector.execute(saved.request(.inspect), credential: nil, sources: [saved.source], stages: [])
                            XCTAssertNil(readback.error); XCTAssertEqual(readback.inspection?.signatureCount, 1)
                        }
                    }
                }
            }
        }
    }

    private func work<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached { try autoreleasepool(invoking: body) }.value
    }

    private func roundTrip(_ input: Data, path: E2PlatformPath, password: String? = nil) async throws -> Data {
        if path == .pdfkit {
            let output = try await work { try E2PlatformPDF.edit(input, password: password) { _ in } }
            try await work { try FoundationStageHostIO.compare(input, output,
                credential: try password.map(EphemeralPDFCredential.init(password:)), pages: 2) }
            return output
        }
        var output = Data()
        try await withFiles(input) { files, client in
            let reply = try await client.execute(files.request(), credential: try password.map(EphemeralPDFCredential.init(password:)),
                sources: [files.source], stages: [files.stage])
            output = try await files.readStage()
            if reply.error != nil {
                retain(input, name: "T017-fidelity-input"); retain(output, name: "T017-fidelity-stage")
                if let observation = client.lastFoundationObservationForQualification {
                    let attachment = XCTAttachment(string: String(describing: observation.diagnostics)); attachment.lifetime = .keepAlways; add(attachment)
                }
            }
            XCTAssertNil(reply.error, "Positive E2 qualification requires real success, including both adapter transitions")
            let receipt = try XCTUnwrap(reply.stage)
            XCTAssertEqual(receipt.contentHash, E2PlatformPDF.hash(output)); XCTAssertEqual(receipt.byteCount, Int64(output.count))
            XCTAssertTrue(client.foundationDrained); XCTAssertNotNil(reply.cleanup)
            let readback = output
            try await work { try FoundationStageHostIO.compare(input, readback,
                credential: try password.map(EphemeralPDFCredential.init(password:)), pages: 2) }
            let source = try await files.readSource(); XCTAssertEqual(source, input)
        }
        return output
    }

    private func retain(_ bytes: Data, name: String, type: String = "com.adobe.pdf") {
        let attachment = XCTAttachment(data: bytes, uniformTypeIdentifier: type)
        attachment.name = name + "-" + E2PlatformPDF.hash(bytes); attachment.lifetime = .keepAlways; add(attachment)
    }

    private func requireRefusal(_ files: E2PlatformFiles, _ client: DocumentWorkerClient, _ reply: FoundationStageReply) async throws {
        XCTAssertNil(reply.stage); XCTAssertNotNil(reply.error); XCTAssertNotNil(reply.cleanup)
        let output = try await files.readStage(); XCTAssertTrue(output.isEmpty)
        let source = try await files.readSource(); XCTAssertEqual(source, files.bytes)
        XCTAssertTrue(client.foundationDrained)
    }

    private func withFiles(_ bytes: Data, _ body: @MainActor (E2PlatformFiles, DocumentWorkerClient) async throws -> Void) async throws {
        let files = try await E2PlatformFiles.create(bytes), client = DocumentWorkerClient()
        do { try await body(files, client) }
        catch { retain(bytes, name: "T017-source-at-failure"); client.close(); try? await files.close(); throw error }
        client.close(); try await files.close()
    }
}

private nonisolated enum E2PlatformPath: Sendable, Equatable { case pdfkit, foundation }

private nonisolated enum T077ApplyWriterDiagnostic {
    // Same synthetic credentials and UInt32 access-option value as the signed Apply positive.
    private static let user = "t077-test-user"
    static let owner = "t077-test-owner"

    static func write(_ source: Data, pages: Int) throws -> Data {
        let pdf = try XCTUnwrap(PDFDocument(data: source))
        let cg = try coreGraphics(source)
        guard !pdf.isEncrypted, !pdf.isLocked, !cg.isEncrypted, cg.isUnlocked,
              pdf.pageCount == pages, cg.numberOfPages == pages else {
            throw OperationError(code: .verificationFailed)
        }
        if pages == 1 {
            guard cg.info == nil else { throw OperationError(code: .verificationFailed) }
        } else {
            let audit = try E2PlatformAudit(source)
            let info = try XCTUnwrap(audit.document.info)
            guard audit.string(info, "Title") == "E2 platform synthetic",
                  audit.string(info, "Author") == "Fixture generator" else {
                throw OperationError(code: .verificationFailed)
            }
        }
        let output = try XCTUnwrap(pdf.dataRepresentation(options: [
            PDFDocumentWriteOption.userPasswordOption.rawValue: user,
            PDFDocumentWriteOption.ownerPasswordOption.rawValue: owner,
            PDFDocumentWriteOption.accessPermissionsOption.rawValue: NSNumber(value: UInt32(0x10))
        ]))
        guard !output.isEmpty else { throw OperationError(code: .verificationFailed) }
        return output
    }

    static func readback(_ source: Data, _ output: Data, pages: Int) throws -> [String] {
        let before = try XCTUnwrap(PDFDocument(data: source))
        let wrong = try XCTUnwrap(PDFDocument(data: output))
        let initiallyLocked = wrong.isLocked
        let wrongAccepted = wrong.unlock(withPassword: "t077-test-wrong")
        let userPDF = try XCTUnwrap(PDFDocument(data: output))
        let userAccepted = userPDF.unlock(withPassword: user)
        let ownerPDF = try XCTUnwrap(PDFDocument(data: output))
        let ownerAccepted = ownerPDF.unlock(withPassword: owner)
        let cg = try coreGraphics(output)
        let cgInitiallyLocked = !cg.isUnlocked
        let cgOwnerAccepted = owner.withCString { cg.unlockWithPassword($0) }
        var report = [
            "PDFKit output encrypted=\(wrong.isEncrypted) initiallyLocked=\(initiallyLocked) wrongAccepted=\(wrongAccepted) lockedAfterWrong=\(wrong.isLocked)",
            "PDFKit synthetic user accepted=\(userAccepted) unlocked=\(!userPDF.isLocked) userRole=\(userPDF.permissionsStatus == .user)",
            "PDFKit synthetic owner accepted=\(ownerAccepted) unlocked=\(!ownerPDF.isLocked) ownerRole=\(ownerPDF.permissionsStatus == .owner)",
            "Core Graphics output encrypted=\(cg.isEncrypted) initiallyLocked=\(cgInitiallyLocked) syntheticOwnerAccepted=\(cgOwnerAccepted) unlocked=\(cg.isUnlocked)"
        ]
        XCTAssertTrue(wrong.isEncrypted && initiallyLocked && cg.isEncrypted && cgInitiallyLocked,
                      "Expected a fresh encrypted reproduction in both readers")
        XCTAssertTrue(ownerAccepted && !ownerPDF.isLocked && cgOwnerAccepted && cg.isUnlocked,
                      "Expected readable output under the known synthetic owner credential")

        let left = before.documentAttributes ?? [:]
        if pages == 2 {
            XCTAssertEqual(left[PDFDocumentAttribute.titleAttribute] as? String, "E2 platform synthetic")
            XCTAssertEqual(left[PDFDocumentAttribute.authorAttribute] as? String, "Fixture generator")
        }
        guard !ownerPDF.isLocked else { return report + ["PDFKit metadata comparison unavailable"] }
        let right = ownerPDF.documentAttributes ?? [:]
        let keys = Set(left.keys).union(right.keys).sorted { String(describing: $0) < String(describing: $1) }
        report.append("PDFKit document attributes before=\(left.count) after=\(right.count)")
        for key in keys {
            let old = describeAttribute(left[key]), new = describeAttribute(right[key])
            let typesMatch = old.type == new.type
            let valuesMatch = (left[key] as? NSObject)?.isEqual(right[key]) == true && old.value == new.value
            report.append("  \(key) typeMatch=\(typesMatch) valueMatch=\(valuesMatch) " +
                          "before=\(old.type) \(old.value) after=\(new.type) \(new.value)")
        }
        return report
    }

    private static func describeAttribute(_ value: Any?) -> (type: String, value: String) {
        guard let value else { return ("absent", "") }
        let type = String(reflecting: Swift.type(of: value))
        if let date = value as? Date { return (type, "\(date.timeIntervalSinceReferenceDate) seconds since reference date") }
        if let number = value as? NSNumber { return ("\(type) (\(String(cString: number.objCType)))", number.stringValue) }
        return (type, String(reflecting: value))
    }

    static func graphChanges(_ before: Data, _ after: Data) throws -> [String] {
        func roots(_ inventory: Data) throws -> [String: Data] {
            var result: [String: Data] = [:]
            for row in try XCTUnwrap(JSONSerialization.jsonObject(with: inventory) as? [[Any]]) {
                let key = try XCTUnwrap(row.first as? String)
                let label = row.count == 3 ? "\(key) page \(row[1])" : key
                result[label] = try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys])
            }
            return result
        }
        let left = try roots(before), right = try roots(after)
        let changes = Set(left.keys).union(right.keys).sorted().filter { left[$0] != right[$0] }
        let oldInfo = String(decoding: try XCTUnwrap(left["Info"]), as: UTF8.self)
        let newInfo = String(decoding: try XCTUnwrap(right["Info"]), as: UTF8.self)
        let other = changes.filter { $0 != "Info" }
        return ["Independent full inventory bytes equal=\(before == after)",
                "Independent Info changed=\(changes.contains("Info"))",
                "  before \(oldInfo)", "  after  \(newInfo)",
                "Other changed independent roots: \(other.isEmpty ? "none" : other.joined(separator: ", "))"]
    }

    private static func coreGraphics(_ bytes: Data) throws -> CGPDFDocument {
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        return try XCTUnwrap(CGPDFDocument(provider))
    }
}

private nonisolated enum T077SerializationCalibration {
    static func serialize(_ input: Data, calibrant: Data) throws -> Data? {
        let clear = try PDFKitStage.authenticated(calibrant, credential: nil)
        let clearAudit = try E2PlatformAudit(calibrant)
        let clearFacts = try LDUPdfNativeStage.inspect(calibrant, password: nil)
        guard !clear.isEncrypted, !clearAudit.document.isEncrypted,
              (clearFacts["securityRevision"] as? NSNumber)?.intValue == -1,
              (clearFacts["signatureCount"] as? NSNumber)?.intValue == 0 else {
            throw OperationError(code: .verificationFailed)
        }
        try requireCanaries(clear, clearAudit)

        guard try isLockedProtected(input) else { throw OperationError(code: .verificationFailed) }
        for (password, expected) in [(nil as String?, OperationErrorCode.passwordRequired),
                                     ("e2-wrong", .authenticationFailed)] {
            let credential = try password.map(EphemeralPDFCredential.init(password:))
            do {
                _ = try PDFKitStage.authenticated(input, credential: credential)
            } catch let error as OperationError where error.code == expected {
                continue
            }
            throw OperationError(code: .verificationFailed)
        }
        let user = try PDFKitStage.authenticated(input, credential: EphemeralPDFCredential(password: E2PlatformPDF.user))
        let owner = try PDFKitStage.authenticated(input, credential: EphemeralPDFCredential(password: E2PlatformPDF.owner))
        let source = try E2PlatformAudit(input, password: E2PlatformPDF.owner)
        let facts = try LDUPdfNativeStage.inspect(input, password: E2PlatformPDF.owner)
        let revision = try XCTUnwrap((facts["securityRevision"] as? NSNumber)?.intValue)
        let bits = try XCTUnwrap((facts["authoredPermissions"] as? NSNumber)?.uint32Value)
        // Unlocking as a user is valid authentication but must never reach this writer.
        guard user.permissionsStatus == .user, user.isEncrypted, !user.isLocked, !isOwnerAuthenticated(user),
              user.allowsDocumentChanges, !user.allowsCopying, !user.allowsPrinting,
              isOwnerAuthenticated(owner), source.document.isEncrypted, (2...6).contains(revision),
              (bits & 0x1c) == 0x08,
              (facts["signatureCount"] as? NSNumber)?.intValue == 0 else {
            throw OperationError(code: .verificationFailed)
        }
        try requireCanaries(owner, source)
        return owner.dataRepresentation()
    }

    static func observe(_ input: Data, output: Data?, calibrant: Data) throws -> [String] {
        let sourceStillProtected = try isLockedProtected(input)
        XCTAssertTrue(sourceStillProtected, "Original fixture must still require a password on fresh reopen")
        var report = ["Method: PDFDocument.dataRepresentation() after fresh owner authentication",
                      "Source still encrypted and locked on fresh reopen: \(sourceStillProtected)"]
        report += preservation(calibrant, password: nil, input, password: E2PlatformPDF.owner,
                               label: "Cleartext calibrant to protected source")
        guard let output else { return report + ["Serialization returned nil"] }
        guard let pdf = PDFDocument(data: output),
              let provider = CGDataProvider(data: output as CFData),
              let cg = CGPDFDocument(provider) else {
            return report + ["Serialization output could not be reopened by both readers"]
        }
        report.append("No-password reopen: PDFKit encrypted=\(pdf.isEncrypted) locked=\(pdf.isLocked); " +
                      "Core Graphics encrypted=\(cg.isEncrypted) unlocked=\(cg.isUnlocked)")
        let agreement = pdf.isEncrypted == cg.isEncrypted && pdf.isLocked == !cg.isUnlocked
        let cleartext = agreement && !cg.isEncrypted && cg.isUnlocked
        let password = cg.isEncrypted && !cg.isUnlocked ? E2PlatformPDF.owner : nil
        let facts = try? LDUPdfNativeStage.inspect(output, password: password)
        let revision = (facts?["securityRevision"] as? NSNumber)?.intValue
        let bits = (facts?["authoredPermissions"] as? NSNumber)?.uint32Value
        let signatures = (facts?["signatureCount"] as? NSNumber)?.intValue
        report.append("PDFium readback (\(password == nil ? "no password" : "fixture owner")): " +
                      "revision=\(revision.map { String($0) } ?? "unavailable"), " +
                      "permission bits=\(bits.map { String($0) } ?? "unavailable"), " +
                      "populated signatures=\(signatures.map { String($0) } ?? "unavailable")")
        if cg.isEncrypted || pdf.isEncrypted {
            report.append("Encryption remains according to at least one fresh reader")
        } else if cleartext && revision == -1 {
            report.append("Cleartext confirmed by passwordless reopen and independent security revision")
        } else {
            report.append("Cleartext unconfirmed")
        }
        if !agreement { report.append("Reader security states disagree") }
        if let signatures, signatures != 0 { report.append("Unexpected populated signature inventory") }
        report += preservation(input, password: E2PlatformPDF.owner, output, password: password,
                               label: "Protected source to no-options output")
        return report
    }

    private static func isOwnerAuthenticated(_ document: PDFDocument) -> Bool {
        document.isEncrypted && !document.isLocked && document.permissionsStatus == .owner
    }

    private static func isLockedProtected(_ bytes: Data) throws -> Bool {
        let pdf = try XCTUnwrap(PDFDocument(data: bytes))
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        let cg = try XCTUnwrap(CGPDFDocument(provider))
        return pdf.isEncrypted && pdf.isLocked && cg.isEncrypted && !cg.isUnlocked
    }

    private static func requireCanaries(_ pdf: PDFDocument, _ audit: E2PlatformAudit) throws {
        guard pdf.pageCount == 2 else { throw OperationError(code: .verificationFailed) }
        for (index, token) in ["E2 ORIGINAL FIRST", "E2 ORIGINAL SECOND"].enumerated() {
            let page = try XCTUnwrap(pdf.page(at: index))
            guard page.string?.contains(token) == true, page.rotation == 0,
                  page.bounds(for: .mediaBox) == CGRect(x: 0, y: 0, width: 300, height: 300) else {
                throw OperationError(code: .verificationFailed)
            }
        }
        let first = try audit.basePixels(page: 0), second = try audit.basePixels(page: 1)
        let info = try XCTUnwrap(audit.document.info)
        let link = try XCTUnwrap(audit.dictionary(try audit.annotation("keep-link"), "A"))
        try audit.requireField(named: "keep-field", type: "Tx")
        guard first != second, first.contains(where: { $0 != 255 }), second.contains(where: { $0 != 255 }),
              audit.string(info, "Title") == "E2 platform synthetic", audit.name(link, "S") == "URI",
              audit.string(link, "URI") == "https://example.invalid/e2-kept",
              try audit.text("keep-field", "V") == "kept" else {
            throw OperationError(code: .verificationFailed)
        }
        for name in ["keep-field", "keep-stamp"] {
            let appearances = try audit.appearance(name)
            guard !appearances.isEmpty, appearances.values.allSatisfy({ !$0.isEmpty }) else {
                throw OperationError(code: .verificationFailed)
            }
        }
    }

    private static func preservation(_ before: Data, password beforePassword: String?, _ after: Data,
                                     password afterPassword: String?, label: String) -> [String] {
        var records = [label]
        func record(_ probe: String, _ compare: () throws -> Bool) {
            do { records.append("  \(probe): \(try compare() ? "match" : "drift")") }
            catch { records.append("  \(probe): readback unavailable") }
        }
        do {
            let left = try E2PlatformAudit(before, password: beforePassword)
            let right = try E2PlatformAudit(after, password: afterPassword)
            let lhs = try PDFKitStage.authenticated(before, credential: beforePassword.map(EphemeralPDFCredential.init(password:)))
            let rhs = try PDFKitStage.authenticated(after, credential: afterPassword.map(EphemeralPDFCredential.init(password:)))
            record("PDFKit page count") { lhs.pageCount == rhs.pageCount }
            for index in 0..<2 {
                let a = try XCTUnwrap(lhs.page(at: index)), b = try XCTUnwrap(rhs.page(at: index))
                let page = "page \(index + 1)"
                record("\(page) text/order") { a.string == b.string }
                record("\(page) media/crop/rotation") {
                    a.rotation == b.rotation && a.bounds(for: .mediaBox) == b.bounds(for: .mediaBox) &&
                        a.bounds(for: .cropBox) == b.bounds(for: .cropBox)
                }
                record("\(page) Core Graphics base pixels") {
                    try left.basePixels(page: index) == right.basePixels(page: index)
                }
                record("\(page) PDFKit pixels with annotations") {
                    a.displaysAnnotations = true
                    b.displaysAnnotations = true
                    return try E2PlatformPDF.raster { a.draw(with: .mediaBox, to: $0) } ==
                        E2PlatformPDF.raster { b.draw(with: .mediaBox, to: $0) }
                }
            }
            record("Retained link action") {
                guard let a = left.optionalAnnotation("keep-link"), let b = right.optionalAnnotation("keep-link"),
                      let x = left.dictionary(a, "A"), let y = right.dictionary(b, "A") else { return false }
                return left.name(x, "S") == right.name(y, "S") && left.string(x, "URI") == right.string(y, "URI")
            }
            record("Registered field names") { try left.fieldNames() == right.fieldNames() }
        } catch {
            records.append("  Page comparisons incomplete")
        }
        do {
            func roots(_ bytes: Data, _ password: String?) throws -> [[Any]] {
                let inventory = try LDUPdfNativeStage.preservation(bytes, password: password)
                return try XCTUnwrap(JSONSerialization.jsonObject(with: inventory) as? [[Any]])
            }
            let left = try roots(before, beforePassword), right = try roots(after, afterPassword)
            let families = ["Info", "AcroForm", "Annots", "Resources"]
            for key in families {
                record(key) {
                    NSArray(array: left.filter { ($0.first as? String) == key })
                        .isEqual(to: right.filter { ($0.first as? String) == key })
                }
            }
            record("Other catalog entries") {
                NSArray(array: left.filter { !families.contains($0.first as? String ?? "") })
                    .isEqual(to: right.filter { !families.contains($0.first as? String ?? "") })
            }
        } catch {
            records.append("  Independent structural inventory unavailable")
        }
        return records
    }
}

nonisolated func t077AuthoredInfoControlPDF() -> Data {
    E2PlatformPDF.registeredFlattenInput()
}

nonisolated func t077SeparateTerminalControlPDF() -> Data {
    E2PlatformPDF.structuralInput(separateTerminal: true)
}

private nonisolated enum E2PlatformPDF {
    // Deliberately public synthetic fixture credentials, never account material.
    static let user = "e2-fixture-user", owner = "e2-fixture-owner"
    static func hash(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }

    static func annotation(_ id: String, _ type: PDFAnnotationSubtype, _ rect: CGRect) -> PDFAnnotation {
        let result = PDFAnnotation(bounds: rect, forType: type, withProperties: nil)
        XCTAssertTrue(result.setValue(id, forAnnotationKey: .name)); result.shouldPrint = true
        return result
    }
    static func widget(_ id: String, _ type: PDFAnnotationWidgetSubtype, _ rect: CGRect) -> PDFAnnotation {
        let result = annotation(id, .widget, rect); result.widgetFieldType = type; result.fieldName = id
        return result
    }
    static func find(_ document: PDFDocument, _ id: String) throws -> PDFAnnotation {
        var result: [PDFAnnotation] = []
        for index in 0..<document.pageCount {
            result += document.page(at: index)?.annotations.filter { ($0.value(forAnnotationKey: .name) as? String) == id } ?? []
        }
        XCTAssertEqual(result.count, 1, "Fixture annotation identity must be unique")
        return try XCTUnwrap(result.first)
    }
    static func edit(_ bytes: Data, password: String? = nil, _ body: (PDFDocument) throws -> Void) throws -> Data {
        let document = try XCTUnwrap(PDFDocument(data: bytes))
        if let password { XCTAssertTrue(document.unlock(withPassword: password)) }
        guard !document.isLocked else { throw OperationError(code: .passwordRequired) }
        try body(document)
        return try XCTUnwrap(document.dataRepresentation())
    }
    static func seed() throws -> Data { try edit(assemble(objects())) { _ in } }

    static func protected(edit: Bool, cleartext: Data? = nil) throws -> Data {
        let document = try XCTUnwrap(PDFDocument(data: cleartext ?? seed()))
        return try XCTUnwrap(document.dataRepresentation(options: [
            PDFDocumentWriteOption.userPasswordOption.rawValue: user,
            PDFDocumentWriteOption.ownerPasswordOption.rawValue: owner,
            PDFDocumentWriteOption.accessPermissionsOption.rawValue:
                NSNumber(value: edit ? PDFAccessPermissions.allowsDocumentChanges.rawValue : UInt(0))]))
    }
    static func requireProtection(_ bytes: Data) throws {
        let wrong = try XCTUnwrap(PDFDocument(data: bytes))
        XCTAssertTrue(wrong.isEncrypted); XCTAssertTrue(wrong.isLocked)
        XCTAssertFalse(wrong.unlock(withPassword: "e2-wrong")); XCTAssertTrue(wrong.isLocked)
        for key in [user, owner] {
            let doc = try XCTUnwrap(PDFDocument(data: bytes))
            XCTAssertTrue(doc.isEncrypted); XCTAssertTrue(doc.isLocked); XCTAssertTrue(doc.unlock(withPassword: key))
            XCTAssertEqual(doc.permissionsStatus, key == user ? .user : .owner)
            if key == user { XCTAssertTrue(doc.allowsDocumentChanges); XCTAssertFalse(doc.allowsCopying); XCTAssertFalse(doc.allowsPrinting) }
            let cg = try E2PlatformAudit(bytes, password: key)
            XCTAssertTrue(cg.document.isEncrypted); XCTAssertTrue(cg.document.isUnlocked)
            XCTAssertEqual(cg.document.numberOfPages, 2)
        }
    }
    static func visible(_ bytes: Data, page index: Int) throws -> Data {
        let document = try XCTUnwrap(PDFDocument(data: bytes)), page = try XCTUnwrap(document.page(at: index))
        page.displaysAnnotations = true
        return try raster { page.draw(with: .mediaBox, to: $0) }
    }
    static func raster(_ draw: (CGContext) throws -> Void) throws -> Data {
        var data = Data(count: 300 * 300 * 4)
        try data.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: 300, height: 300,
                bitsPerComponent: 8, bytesPerRow: 1200, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 300, height: 300))
            try draw(context)
        }
        return data
    }

    static func outsideSelectedPixelDifferences(_ a: Data, _ b: Data, rectangles: [[Int]]) throws -> Int {
        guard a.count == 300 * 300 * 4, b.count == a.count,
              rectangles.allSatisfy({ $0.count == 4 && $0[0] <= $0[2] && $0[1] <= $0[3] }) else {
            throw OperationError(code: .verificationFailed)
        }
        // Render the original one-pixel allowance in PDF coordinates through
        // the same bitmap context. Raw storage rows are not PDF-space Y values.
        let mask = try raster { context in
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            for rect in rectangles {
                context.fill(CGRect(x: rect[0] - 1, y: rect[1] - 1,
                    width: rect[2] - rect[0] + 3, height: rect[3] - rect[1] + 3))
            }
        }
        var difference = 0
        for offset in stride(from: 0, to: a.count, by: 4) where mask[offset] != 0 {
            if a[offset..<(offset + 4)] != b[offset..<(offset + 4)] { difference += 1 }
        }
        return difference
    }

    /// Only an INPUT fixture author: this does not implement or stand in for
    /// forms creation. A real field root exercises the real flatten helper's
    /// removal API; output must pass the unchanged field/appearance/pixel gates.
    static func registeredFlattenInput(incomingReply: Bool = false) -> Data {
        var values = objects()
        values[0] = values[0].replacingOccurrences(of: "/Fields [10 0 R]", with: "/Fields [10 0 R 16 0 R]")
        values[2] = values[2].replacingOccurrences(of: "/Annots [14 0 R]",
            with: "/Annots [14 0 R 15 0 R 16 0 R" + (incomingReply ? " 19 0 R]" : "]"))
        values += [
            "<< /Type /Annot /Subtype /Square /NM (flatten-square) /Rect [20 40 80 65] /P 3 0 R /F 4 /AP << /N 17 0 R >> >>",
            "<< /Type /Annot /Subtype /Widget /FT /Tx /T (flatten-field) /NM (flatten-field) /V (FIXED VALUE) /Rect [20 90 140 115] /P 3 0 R /F 4 /DA (/F1 12 Tf 0 g) /AP << /N 18 0 R >> >>",
            stream("1 1 0 rg 0 0 60 25 re f\n1 0 0 RG 0.5 0.5 59 24 re S\n",
                dictionary: "/Type /XObject /Subtype /Form /BBox [0 0 60 25] /Resources << >>"),
            stream("BT /F1 12 Tf 2 8 Td (FIXED VALUE) Tj ET\n",
                dictionary: "/Type /XObject /Subtype /Form /BBox [0 0 120 25] /Resources << /Font << /F1 7 0 R >> >>")
        ]
        if incomingReply {
            values.append("<< /Type /Annot /Subtype /Text /NM (incoming-reply) /Rect [180 90 200 110] /F 4 /IRT 15 0 R /Contents (surviving reply) >>")
        }
        return assemble(values)
    }

    /// Separate rendering control only, never passed to the flatten producer.
    /// The original registeredFlattenInput is untouched. Its AP, resources and
    /// page geometry are copied literally into an ordinary Stamp carrier so the
    /// parent can distinguish stored-AP paint from editable-widget presentation.
    static func registeredStoredAPCarrierInput() -> Data {
        var values = objects()
        values[2] = values[2].replacingOccurrences(of: "/Annots [14 0 R]", with: "/Annots [14 0 R 15 0 R 16 0 R]")
        values += [
            "<< /Type /Annot /Subtype /Square /NM (flatten-square) /Rect [20 40 80 65] /P 3 0 R /F 4 /AP << /N 17 0 R >> >>",
            "<< /Type /Annot /Subtype /Stamp /NM (flatten-field) /Rect [20 90 140 115] /P 3 0 R /F 4 /AP << /N 18 0 R >> >>",
            stream("1 1 0 rg 0 0 60 25 re f\n1 0 0 RG 0.5 0.5 59 24 re S\n",
                dictionary: "/Type /XObject /Subtype /Form /BBox [0 0 60 25] /Resources << >>"),
            stream("BT /F1 12 Tf 2 8 Td (FIXED VALUE) Tj ET\n",
                dictionary: "/Type /XObject /Subtype /Form /BBox [0 0 120 25] /Resources << /Font << /F1 7 0 R >> >>")
        ]
        return assemble(values)
    }

    /// Additional INPUT fixtures only. Existing fixtures/oracles remain intact.
    /// A registered text field uses an exact clipped AP and a font resource with
    /// an opaque, decoded stream property that a redraw cannot recreate.
    static func structuralInput(grouped: Bool = false, separateTerminal: Bool = false, refusal: String = "") -> Data {
        var values = objects()
        values[0] = values[0].replacingOccurrences(of: "/Fields [10 0 R]",
            with: grouped ? "/Fields [10 0 R 20 0 R]" : "/Fields [10 0 R 16 0 R]")
        values[2] = values[2].replacingOccurrences(of: "/Annots [14 0 R]",
            with: grouped ? "/Annots [14 0 R 15 0 R 16 0 R 19 0 R]" : "/Annots [14 0 R 15 0 R 16 0 R]")
        values[6] = "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /LDUPdfOriginalProperty 21 0 R >>"
        values += [
            "<< /Type /Annot /Subtype /Square /NM (flatten-square) /Rect [20 40 80 65] /P 3 0 R /F 4 /AP << /N 17 0 R >> >>",
            "<< /Type /Annot /Subtype /Widget /FT /Tx /T (flatten-field) /NM (flatten-field) /V (FIXED VALUE) /Rect [20 90 140 115] /P 3 0 R /F 4 /Ff 0 /DA (/F1 12 Tf 0 g) /AP << /N 18 0 R >>" + (grouped ? " /Parent 20 0 R" : "") + " >>",
            stream("1 1 0 rg 0 0 60 25 re f\n1 0 0 RG 0.5 0.5 59 24 re S\n",
                dictionary: "/Type /XObject /Subtype /Form /BBox [0 0 60 25] /Resources << >>"),
            stream("q 0 0 120 25 re W n BT /F1 12 Tf 2 8 Td (FIXED VALUE) Tj ET Q\n",
                dictionary: "/Type /XObject /Subtype /Form /BBox [0 0 120 25] /Matrix [1 0 0 1 0 0] /Resources << /Font << /F1 7 0 R >> >>"),
            grouped ? "<< /Type /Annot /Subtype /Widget /FT /Tx /T (group-survivor) /NM (group-survivor) /V (sibling value) /F 36 /Ff 0 /Rect [160 90 260 115] /P 3 0 R /Parent 20 0 R /AP << /N 9 0 R >> >>" : "null",
            grouped ? "<< /T (group-root) /FT /Tx /V (group definition value) /Ff 0 /Kids [16 0 R 19 0 R] >>" : "null",
            stream("opaque resource bytes\u{0}tail\n\n", dictionary: "/LDUPdfUndeclaredProperty (retain exactly)")
        ]
        if separateTerminal {
            values[0] = values[0].replacingOccurrences(of: "/Fields [10 0 R 16 0 R]", with: "/Fields [10 0 R 20 0 R]")
            values[15] = "<< /Type /Annot /Subtype /Widget /NM (flatten-field) /Rect [20 90 140 115] /P 3 0 R /F 4 /Parent 20 0 R /AP << /N 18 0 R >> >>"
            values[19] = "<< /T (flatten-field) /FT /Tx /V (FIXED VALUE) /Ff 0 /Kids [16 0 R] >>"
        }
        switch refusal {
        case "ambiguous": values[13] = values[13].replacingOccurrences(of: "(keep-note)", with: "(flatten-square)")
        case "unregistered": values[0] = values[0].replacingOccurrences(of: "/Fields [10 0 R 16 0 R]", with: "/Fields [10 0 R]")
        case "missingAP": values[15] = values[15].replacingOccurrences(of: "/AP << /N 18 0 R >>", with: "")
        case "matrix": values[17] = values[17].replacingOccurrences(of: "[1 0 0 1 0 0]", with: "[1 0.5 0 1 0 0]")
        case "cycle": values[15] = values[15].replacingOccurrences(of: "/Ff 0", with: "/Ff 0 /Kids [16 0 R]")
        case "resourceCycle": values[6] = values[6].replacingOccurrences(of: "21 0 R", with: "18 0 R")
        case "undeclaredLength": values[20] = "<< /Length1 21 /LDUPdfUndeclaredProperty (retain exactly) >>\nstream\nopaque resource bytes\n\nendstream"
        case "action": values[15] = values[15].replacingOccurrences(of: "/Ff 0", with: "/Ff 0 /A << /S /URI /URI (https://example.invalid/selected) >>")
        default: break
        }
        return assemble(values)
    }

    /// New well-formed registered inputs. The old PDFKit authoring is retained
    /// separately below as a refusal fixture, never silently repaired.
    static func contractInput(kind: String = "text", refusal: String = "") -> Data {
        var values = objects()
        values[0] = values[0].replacingOccurrences(of: "/Fields [10 0 R]", with: "/Fields [10 0 R 16 0 R]")
        values[2] = values[2].replacingOccurrences(of: "/Annots [14 0 R]", with: "/Annots [14 0 R 15 0 R 16 0 R]")
        let text = kind == "empty" ? "q Q\n" : kind == "runs" ?
            "q 0 0 120 25 re W n BT /F1 12 Tf 2 8 Td (FIXED ) Tj (VALUE) Tj ET Q\n" :
            "BT /F1 12 Tf 2 8 Td (FIXED VALUE) Tj ET\n"
        values += [
            "<< /Type /Annot /Subtype /Square /NM (flatten-square) /Rect [20 40 80 65] /P 3 0 R /F 4 /AP << /N 17 0 R >> >>",
            "<< /Type /Annot /Subtype /Widget /FT /Tx /T (flatten-field) /NM (flatten-field) /V (\(kind == "empty" ? "" : "FIXED VALUE")) /Rect [20 90 140 115] /P 3 0 R /F 4 /Ff 0 /DA (/F1 12 Tf 0 g) /AP << /N 18 0 R >> >>",
            stream("1 1 0 rg 0 0 60 25 re f\n1 0 0 RG 0.5 0.5 59 24 re S\n",
                dictionary: "/Type /XObject /Subtype /Form /BBox [0 0 60 25] /Resources << >>"),
            stream(text, dictionary: "/Type /XObject /Subtype /Form /BBox [0 0 120 25] /Matrix [1 0 0 1 0 0] /Resources << /Font << /F1 7 0 R >> /LDUPdfProofResource 19 0 R >>"),
            stream("original opaque resource\u{0}tail\n", dictionary: "/LDUPdfKeep (exact)")
        ]
        if kind == "checkbox" || kind == "radio" || kind == "push" {
            let flags = kind == "push" ? 65536 : kind == "radio" ? 32768 : 0
            values[15] = "<< /Type /Annot /Subtype /Widget /FT /Btn /T (flatten-field) /NM (flatten-field) " +
                (kind == "push" ? "" : "/V /Yes /AS /Yes ") +
                "/Rect [20 90 140 115] /P 3 0 R /F 4 /Ff \(flags) /AP << /N " +
                (kind == "push" ? "18 0 R" : "<< /Off 20 0 R /Yes 18 0 R >>") + " >> >>"
            values.append(stream("0 0 120 25 re S\n", dictionary: "/Type /XObject /Subtype /Form /BBox [0 0 120 25] /Resources << >>"))
        }
        switch refusal {
        case "stale": values[15] = values[15].replacingOccurrences(of: "/V (FIXED VALUE)", with: "/V (CURRENT VALUE)")
        case "empty-stale": values[15] = values[15].replacingOccurrences(of: "/V (FIXED VALUE)", with: "/V ()")
        case "missing": values[15] = values[15].replacingOccurrences(of: "/AP << /N 18 0 R >>", with: "")
        case "need": values[0] = values[0].replacingOccurrences(of: "/AcroForm <<", with: "/AcroForm << /NeedAppearances true")
        case "state": values[15] = values[15].replacingOccurrences(of: "/AS /Yes", with: "/AS /Off")
        case "missing-state": values[15] = values[15].replacingOccurrences(of: "/AS /Yes", with: "/AS /Absent")
        case "encoding": values[6] = "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding << /BaseEncoding /WinAnsiEncoding /Differences [65 /Z] >> >>"
        case "cid": values[6] = "<< /Type /Font /Subtype /Type0 /BaseFont /Helvetica /Encoding /Identity-H /DescendantFonts [] >>"
        case "hex": values[17] = stream("BT /F1 12 Tf 2 8 Td <46495845442056414c5545> Tj ET\n", dictionary: "/Type /XObject /Subtype /Form /BBox [0 0 120 25] /Resources << /Font << /F1 7 0 R >> >>")
        case "escape": values[17] = stream("BT /F1 12 Tf 2 8 Td (FIXED\\040VALUE) Tj ET\n", dictionary: "/Type /XObject /Subtype /Form /BBox [0 0 120 25] /Resources << /Font << /F1 7 0 R >> >>")
        case "nested": values[17] = stream("/Nested Do\n", dictionary: "/Type /XObject /Subtype /Form /BBox [0 0 120 25] /Resources << /XObject << /Nested 9 0 R >> >>")
        case "text-matrix": values[17] = stream("BT /F1 12 Tf 0 0 0 0 2 8 Tm (FIXED VALUE) Tj ET\n", dictionary: "/Type /XObject /Subtype /Form /BBox [0 0 120 25] /Resources << /Font << /F1 7 0 R >> >>")
        case "multiline", "password", "comb", "rich":
            let flag = ["multiline": 4096, "password": 8192, "comb": 16777216, "rich": 33554432][refusal]!
            values[15] = values[15].replacingOccurrences(of: "/Ff 0", with: "/Ff \(flag)")
        case "choice": values[15] = values[15].replacingOccurrences(of: "/FT /Tx", with: "/FT /Ch")
        case "length": values[17] = values[17].replacingOccurrences(of: "/Length \(text.utf8.count)", with: "/Length 1")
        case "unregistered": values[0] = values[0].replacingOccurrences(of: "/Fields [10 0 R 16 0 R]", with: "/Fields [10 0 R]")
        default: break
        }
        return assemble(values)
    }

    static func backgroundFillInput(_ payload: String) -> Data {
        var values = reviewObjects("visible")
        values[17] = stream(payload + "\n", dictionary: "/Type /XObject /Subtype /Form /BBox [0 0 120 25] /Resources << /Font << /F1 7 0 R >> >>")
        return assemble(values)
    }

    /// Independent review fixtures. Existing fixture generators are untouched.
    private static func reviewObjects(_ variant: String) -> [String] {
        var values = objects()
        values[0] = values[0].replacingOccurrences(of: "/Fields [10 0 R]", with: "/Fields [10 0 R 16 0 R]")
        values[2] = values[2].replacingOccurrences(of: "/Annots [14 0 R]", with: "/Annots [14 0 R 15 0 R 16 0 R]")
        let form = "/Type /XObject /Subtype /Form /BBox [0 0 120 25] /Resources << /Font << /F1 7 0 R >> >>"
        var text = "q 0 0 120 25 re W n BT /F1 12 Tf 2 8 Td (FIXED VALUE) Tj ET Q\n"
        switch variant {
        case "clipped": text = "q 0 20 120 5 re W n BT /F1 12 Tf 2 8 Td (FIXED VALUE) Tj ET Q\n"
        case "outside": text = "BT /F1 12 Tf 120 0 Td 2 8 TD (FIXED VALUE) Tj ET\n"
        case "white-gray": text = "1 g BT /F1 12 Tf 2 8 Td (FIXED VALUE) Tj ET\n"
        case "white-rgb": text = "1 1 1 rg BT /F1 12 Tf 2 8 Td (FIXED VALUE) Tj ET\n"
        case "path-old": text = "0 g 2 5 10 15 re 4 7 6 11 re f* 16 5 m 16 20 l 18 20 l 18 7 l 24 7 l 24 5 l h f 28 5 10 15 re 30 7 6 11 re f* q 0 20 120 5 re W n BT /F1 12 Tf 2 8 Td (FIXED VALUE) Tj ET Q\n"
        case "zero-clip": text = "q 0 0 0 25 re W n BT /F1 12 Tf 2 8 Td (FIXED VALUE) Tj ET Q\n"
        case "empty-intersection": text = "q 0 0 10 10 re W n 20 20 10 5 re W n BT /F1 12 Tf 2 8 Td (FIXED VALUE) Tj ET Q\n"
        case "stroke-text": text = "BT /F1 12 Tf 1 Tr 2 8 Td (FIXED VALUE) Tj ET\n"
        case "invisible-text": text = "BT /F1 12 Tf 3 Tr 2 8 Td (FIXED VALUE) Tj ET\n"
        case "cm": text = "1 0 0 1 400 0 cm BT /F1 12 Tf 2 8 Td (FIXED VALUE) Tj ET\n"
        case "cmyk": text = "0 0 0 1 k BT /F1 12 Tf 2 8 Td (FIXED VALUE) Tj ET\n"
        case "gray": text = "0.2 g " + text
        case "rgb": text = "0.1 0.2 0.3 rg " + text
        case "restored-colour": text = "q 1 g Q " + text
        case "even-odd-clip": text = text.replacingOccurrences(of: " W n", with: " W* n")
        case "text-position": text = "q 0 0 120 25 re W n BT /F1 12 Tf 1.2 0 0 1.1 1 6 Tm 1 1 Td 1 1 TD (FIXED VALUE) Tj ET Q\n"
        default: break
        }
        values += [
            "<< /Type /Annot /Subtype /Square /NM (flatten-square) /Rect [20 40 80 65] /P 3 0 R /F 4 /AP << /N 17 0 R >> >>",
            "<< /Type /Annot /Subtype /Widget /FT /Tx /T (flatten-field) /NM (flatten-field) /V (FIXED VALUE) /Rect [20 90 140 115] /P 3 0 R /F 4 /Ff 0 /AP << /N 18 0 R >> >>",
            stream("1 1 0 rg 0 0 60 25 re f\n1 0 0 RG 0.5 0.5 59 24 re S\n",
                dictionary: "/Type /XObject /Subtype /Form /BBox [0 0 60 25] /Resources << >>"),
            stream(text, dictionary: form)
        ]
        switch variant {
        case "geometry":
            values[16] = stream("1 1 0 rg 5 7 30 10 re f\n1 0 0 RG 5.5 7.5 29 9 re S\n",
                dictionary: "/Type /XObject /Subtype /Form /BBox [5 7 35 17] /Matrix [2 0 0 2 4 8] /Resources << >>")
            values[17] = stream("q 10 20 60 25 re W n BT /F1 8 Tf 12 28 Td (FIXED VALUE) Tj ET Q\n",
                dictionary: "/Type /XObject /Subtype /Form /BBox [10 20 70 45] /Matrix [2 0 0 4 8 12] /Resources << /Font << /F1 7 0 R >> >>")
        case "alias-annots":
            values.append("[14 0 R 15 0 R 16 0 R]")
            values[2] = values[2].replacingOccurrences(of: "/Annots [14 0 R 15 0 R 16 0 R]",
                with: "/Annots 19 0 R /SavedAnnotations 19 0 R")
        case "alias-fields":
            values.append("[10 0 R 16 0 R]")
            values[0] = values[0].replacingOccurrences(of: "/Fields [10 0 R 16 0 R]",
                with: "/Fields 19 0 R /SavedFields 19 0 R")
        case "alias-kids", "inactive-radio", "stale-radio", "stale-radio-on":
            let radio = variant != "alias-kids"
            values[0] = values[0].replacingOccurrences(of: "/Fields [10 0 R 16 0 R]", with: "/Fields [10 0 R 19 0 R]")
            values[2] = values[2].replacingOccurrences(of: "15 0 R 16 0 R]", with: "15 0 R 16 0 R 21 0 R]")
            values[15] = "<< /Type /Annot /Subtype /Widget /NM (flatten-field) /Rect [20 90 140 115] /P 3 0 R /F 4 /Parent 19 0 R /AP << /N " +
                (radio ? "<< /Off 22 0 R /Yes 18 0 R >>" : "18 0 R") + " >> " + (radio ? "/AS /\(variant == "stale-radio-on" ? "Yes" : "Off")" : "") + " >>"
            values += [
                radio ? "<< /T (radio-group) /FT /Btn /Ff 32768 /V /\(variant == "stale-radio" ? "Yes" : "Beta") /Kids 20 0 R >>" :
                    "<< /T (flatten-group) /FT /Tx /V (FIXED VALUE) /Kids 20 0 R /SavedKids 20 0 R >>",
                "[16 0 R 21 0 R]",
                "<< /Type /Annot /Subtype /Widget /NM (group-survivor) /Rect [160 90 280 115] /P 3 0 R /F 36 /Parent 19 0 R /AP << /N " +
                    (radio ? "<< /Off 22 0 R /Beta 18 0 R >>" : "18 0 R") + " >> " + (radio ? "/AS /Beta" : "") + " >>",
                stream("0 0 120 25 re S\n", dictionary: "/Type /XObject /Subtype /Form /BBox [0 0 120 25] /Resources << >>")
            ]
        case "selected-action", "unselected-action":
            values[10] = "<< /Type /Annot /Subtype /Link /NM (keep-link) /Rect [20 150 160 170] /A << /S /ResetForm /Fields [\(variant == "selected-action" ? 16 : 10) 0 R] >> >>"
        case "flate-page", "flate-page-array", "flate-appearance":
            let count = variant == "flate-page-array" ? 4 * 1024 * 1024 + 1 : 8 * 1024 * 1024 + 1
            let encoded = reviewDeflatedSpaces(count).map { String(format: "%02x", $0) }.joined() + ">\n"
            let compressed = stream(encoded, dictionary: "/Filter [/ASCIIHexDecode /FlateDecode] " + (variant == "flate-appearance" ? form : ""))
            if variant == "flate-appearance" { values[17] = compressed }
            else {
                values[4] = compressed
                if variant == "flate-page-array" {
                    values[2] = values[2].replacingOccurrences(of: "/Contents 5 0 R", with: "/Contents [5 0 R 5 0 R]")
                }
            }
        default: break
        }
        return values
    }

    static func reviewInput(_ variant: String) -> Data { assemble(reviewObjects(variant)) }

    /// Separate reproductions; no pre-existing positive fixture is changed.
    /// Each Tj origin is (2,8), strictly inside BBox and the positive-area clip.
    /// Only the control's Tj payload or clip operator differs, never Rect/Matrix.
    static func followupTextExtentInput(_ variant: String, blank: Bool = false, unclipped: Bool = false) -> Data {
        var values = reviewObjects("visible")
        let leading = variant == "leading-spaces-clip" || variant == "leading-spaces-bbox"
        let value = (leading ? String(repeating: " ", count: 128) : "") + "FIXED VALUE"
        let clip: String
        switch variant {
        case "origin-clip": clip = "1.99 7.99 0.02 0.02 re W n "
        case "leading-spaces-clip": clip = "0 0 10 25 re W n "
        case "partial-clip": clip = "0 0 25 25 re W n "
        default: clip = "0 0 120 25 re W n "
        }
        let size = variant == "tiny-font" ? "0.000000000001" : "12"
        let position = variant == "tiny-matrix" ? "0.000000000001 0 0 0.000000000001 2 8 Tm" : "2 8 Td"
        let contents = "q " + (unclipped ? "0 0 120 25 re W n " : clip) +
            "BT /F1 \(size) Tf \(position) (\(blank ? "" : value)) Tj ET Q\n"
        values[15] = values[15].replacingOccurrences(of: "/V (FIXED VALUE)", with: "/V (\(value))")
        values[17] = stream(contents, dictionary: "/Type /XObject /Subtype /Form /BBox [0 0 120 25] /Resources << /Font << /F1 7 0 R >> >>")
        return assemble(values)
    }

    /// Separate measured-rule fixtures; existing generators/comparators stay exact.
    static func measuredVisibilityInput(value: String = "FIXED VALUE", font: String = "Helvetica",
                                        encoding: String = "", variant: String = "") -> Data {
        var values = reviewObjects("visible")
        let current = ["leading-outside", "leading-visible"].contains(variant) ? String(repeating: " ", count: 128) + value :
            variant == "glyph-cap" ? String(repeating: "I", count: 257) : variant == "spaces-only" ? "   " : value
        let size = variant == "tiny" ? "0.000000000001" : variant == "max-font" ? "1000" : "12"
        let position = variant == "tiny-matrix" ? "0.000000000001 0 0 0.000000000001 8 16 Tm" : "8 16 Td"
        let clip = variant == "partial" ? "0 0 25 50 re W n " :
            variant == "hidden" ? "7.99 15.99 0.02 0.02 re W n " : ""
        let colour = variant == "white" ? "1 g " : variant == "near-white" ? "0.999999999 g " : "0 g "
        let mode = variant == "invisible" ? "3 Tr " : ""
        let bbox = variant == "canvas-cap" ? "0 0 100000 100000" : variant == "leading-visible" ? "0 0 600 50" : "0 0 240 50"
        let contents = "q \(clip)\(colour)BT /F1 \(size) Tf \(position) \(mode)(\(current)) Tj ET Q\n"
        values[6] = "<< /Type /Font /Subtype /Type1 /BaseFont /\(font) \(encoding) >>"
        values[15] = values[15].replacingOccurrences(of: "/V (FIXED VALUE)", with: "/V (\(current))")
            .replacingOccurrences(of: "/Rect [20 90 140 115]", with: "/Rect [20 90 260 140]")
        values[17] = stream(contents, dictionary: "/Type /XObject /Subtype /Form /BBox [\(bbox)] /Resources << /Font << /F1 7 0 R >> >>")
        if variant == "canvas-cap" {
            values[2] = values[2].replacingOccurrences(of: "/MediaBox [0 0 300 300]", with: "/MediaBox [0 0 100000 100000]")
            values[15] = values[15].replacingOccurrences(of: "/Rect [20 90 260 140]", with: "/Rect [20 90 50020 50090]")
        }
        return assemble(values)
    }

    /// Independent CGPDF page renderer at exactly four samples per PDF point;
    /// no PDFKit live Widget, producer output, or changed old pixel comparator.
    static func measuredVisibilityRaster288(value: String, variant: String = "") throws -> Data {
        let source = measuredVisibilityInput(value: value, variant: variant)
        let reference = try E2StoredAPReference.build(source, selected: ["flatten-field"])
        let provider = try XCTUnwrap(CGDataProvider(data: reference as CFData))
        let document = try XCTUnwrap(CGPDFDocument(provider)), page = try XCTUnwrap(document.page(at: 1))
        let width = 240 * 4, height = 50 * 4
        var pixels = Data(count: width * height * 4)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setAllowsAntialiasing(true); context.setShouldAntialias(true)
            context.setShouldSmoothFonts(false); context.setAllowsFontSmoothing(false)
            context.setAllowsFontSubpixelPositioning(true); context.setShouldSubpixelPositionFonts(true)
            context.setAllowsFontSubpixelQuantization(false); context.setShouldSubpixelQuantizeFonts(false)
            context.scaleBy(x: 4, y: 4); context.translateBy(x: -20, y: -90)
            context.drawPDFPage(page)
        }
        return pixels
    }

    /// Cyclic graph controls, independent of producer output. Alias clones
    /// have equal contents but distinct object identities; references to page,
    /// parent, field, action, arrays, dictionaries and streams must all survive.
    static func followupActionEvidenceInput(_ change: String = "", admitted: Bool = false) throws -> Data {
        var values = reviewObjects("unselected-action")
        values[0] = values[0].replacingOccurrences(of: "/Fields [10 0 R 16 0 R]", with: "/Fields [19 0 R 16 0 R]")
        values[9] = values[9].replacingOccurrences(of: "/F 4", with: "/F 4 /Parent 19 0 R /TU (kept label) /LDUPdfIncoming 20 0 R")
        values[10] = values[10].replacingOccurrences(of: "/A << /S /ResetForm /Fields [10 0 R] >>", with: "/A 20 0 R")
        values += [
            "<< /T (kept-group) /FT /Tx /V (parent value) /Kids [10 0 R] >>", // 19
            "<< /S /ResetForm /Flags 0 /Fields 21 0 R /LDUPdfField 10 0 R /LDUPdfFieldAgain 10 0 R /LDUPdfTargetsAgain 21 0 R /LDUPdfPayload 22 0 R /LDUPdfPayloadAgain 22 0 R /LDUPdfOptions 23 0 R /LDUPdfOptionsAgain 23 0 R >>", // 20
            "[10 0 R]", // 21
            stream("action property bytes\n", dictionary: "/LDUPdfKeep (exact)"), // 22
            "<< /Kind /Preserve /Self 23 0 R /Payload 22 0 R >>", // 23
            "<< /Kind /Preserve /Self 24 0 R /Payload 22 0 R >>", // 24: equal clone
            "[10 0 R]", // 25: equal clone
            stream("action property bytes\n", dictionary: "/LDUPdfKeep (exact)") // 26: equal clone
        ]
        if admitted {
            // Match the existing native inventory's explicit invariant: page
            // identity and Parent back edges are supported, arbitrary active
            // dictionary/array cycles refuse. Keep all repeated aliases and
            // the action's Fields/field links, full Parent/Kids and page links.
            values[9] = values[9].replacingOccurrences(of: " /LDUPdfIncoming 20 0 R", with: "")
            values[22] = values[22].replacingOccurrences(of: " /Self 23 0 R", with: "")
            values[23] = values[23].replacingOccurrences(of: " /Self 24 0 R", with: "")
        }
        switch change {
        case "target": values[20] = "[19 0 R]"
        case "action-key": values[19] = values[19].replacingOccurrences(of: "/Flags 0 ", with: "")
        case "action-dictionary": values[19] = values[19].replacingOccurrences(of: "/S /ResetForm", with: "/S /Named /N /NextPage")
        case "field-key": values[9] = values[9].replacingOccurrences(of: "/TU (kept label) ", with: "")
        case "parent-key": values[18] = values[18].replacingOccurrences(of: "/V (parent value) ", with: "")
        case "page-target": values[9] = values[9].replacingOccurrences(of: "/P 4 0 R", with: "/P 3 0 R")
        case "stream-byte": values[21] = stream("action property Bytes\n", dictionary: "/LDUPdfKeep (exact)")
        case "stream-key": values[21] = stream("action property bytes\n")
        case "dictionary-alias": values[19] = values[19].replacingOccurrences(of: "/LDUPdfOptionsAgain 23 0 R", with: "/LDUPdfOptionsAgain 24 0 R")
        case "array-alias": values[19] = values[19].replacingOccurrences(of: "/LDUPdfTargetsAgain 21 0 R", with: "/LDUPdfTargetsAgain 25 0 R")
        case "stream-alias": values[19] = values[19].replacingOccurrences(of: "/LDUPdfPayloadAgain 22 0 R", with: "/LDUPdfPayloadAgain 26 0 R")
        case "renumber":
            // Permute only the added objects; Root=1 and Info=8 stay fixed.
            // No stream payload contains reference syntax in these fixtures.
            let mapping = Dictionary(uniqueKeysWithValues: (19...26).map { ($0, 45 - $0) })
            let pattern = try NSRegularExpression(pattern: #"\b([0-9]+) 0 R\b"#)
            var rewritten = values
            for (index, value) in values.enumerated() {
                var text = value
                for match in pattern.matches(in: value, range: NSRange(value.startIndex..., in: value)).reversed() {
                    guard let number = Int((value as NSString).substring(with: match.range(at: 1))) else {
                        throw OperationError(code: .verificationFailed)
                    }
                    if let replacement = mapping[number], let range = Range(match.range(at: 1), in: text) {
                        text.replaceSubrange(range, with: String(replacement))
                    }
                }
                rewritten[(mapping[index + 1] ?? (index + 1)) - 1] = text
            }
            values = rewritten
        default: break
        }
        return assemble(values)
    }

    /// Independent control/forgeries, never producer output and never the
    /// reference builder. Constants describe this unchanged geometry fixture.
    static func followupGeometryOracleOutput(_ change: String = "") -> Data {
        var values = reviewObjects("geometry")
        values[0] = values[0].replacingOccurrences(of: "/Fields [10 0 R 16 0 R]", with: "/Fields [10 0 R]")
        values[2] = values[2].replacingOccurrences(of: "/Annots [14 0 R 15 0 R 16 0 R]", with: "/Annots [14 0 R]")
            .replacingOccurrences(of: "/Font << /F1 7 0 R >>", with: "/Font << /F1 7 0 R >> /XObject << /Square 17 0 R /Text 18 0 R >>")
        if change == "matrix" {
            values[17] = values[17].replacingOccurrences(of: "/Matrix [2 0 0 4 8 12]", with: "/Matrix [1 0 0 1 0 0]")
        }
        let x = change == "position" ? "-7" : "-8"
        let clip = change == "clip" ? "20 90 25 25 re W n " : ""
        values[4] = stream("q\nBT /F1 14 Tf 20 265 Td (E2 ORIGINAL FIRST) Tj ET\n0.2 0.6 0.3 rg 200 200 30 25 re f\nQ\n" +
            "q 1 0 0 1.25 6 12.5 cm /Square Do Q\nq \(clip)1 0 0 0.25 \(x) 67 cm /Text Do Q\n")
        return assemble(values)
    }

    /// Fixed-Huffman zlib: one space then distance-one, length-258 matches.
    /// No inflated buffer or compression dependency; ~54 KiB for >8 MiB decoded.
    private static func reviewDeflatedSpaces(_ count: Int) -> Data {
        precondition(count > 0 && count <= 9 * 1024 * 1024)
        var output = Data([0x78, 0x01]), byte: UInt8 = 0, used = 0
        func bit(_ value: Int) {
            byte |= UInt8(value & 1) << used; used += 1
            if used == 8 { output.append(byte); byte = 0; used = 0 }
        }
        func code(_ symbol: Int) {
            let value: Int, width: Int
            if symbol <= 143 { value = 0x30 + symbol; width = 8 }
            else if symbol <= 255 { value = 0x190 + symbol - 144; width = 9 }
            else if symbol <= 279 { value = symbol - 256; width = 7 }
            else { value = 0xc0 + symbol - 280; width = 8 }
            for shift in (0..<width).reversed() { bit(value >> shift) }
        }
        bit(1); bit(1); bit(0); code(32)
        var remaining = count - 1
        while remaining >= 258 { code(285); for _ in 0..<5 { bit(0) }; remaining -= 258 }
        for _ in 0..<remaining { code(32) }
        code(256); if used > 0 { output.append(byte) }
        let n = UInt64(count), modulus: UInt64 = 65521
        let a = (1 + 32 * n) % modulus, b = (n + 16 * n * (n + 1)) % modulus
        let adler = (b << 16) | a
        for shift in [24, 16, 8, 0] { output.append(UInt8((adler >> shift) & 255)) }
        return output
    }

    static func reviewScanInput(_ variant: String) -> Data {
        var values = reviewObjects("visible")
        values += [variant == "scan-budget" ? "%" + String(repeating: "x", count: 8 * 1024 * 1024 + 1) + "\nnull" : "null", "null"]
        let bytes = assemble(values)
        guard variant != "scan-budget", var text = String(data: bytes, encoding: .utf8),
              let xrefRange = text.range(of: "xref\n0 ") else { return bytes }
        if variant == "duplicate-offset" {
            let suffix = text[xrefRange.lowerBound...]
            var lines = suffix.components(separatedBy: "\n")
            // xref, subsection, free entry, then objects 1...20.
            lines[22] = lines[21]
            text.replaceSubrange(xrefRange.lowerBound..., with: lines.joined(separator: "\n"))
        } else if variant == "header-object" {
            text = text.replacingOccurrences(of: "19 0 obj\n", with: "29 0 obj\n")
        } else if variant == "header-generation" {
            text = text.replacingOccurrences(of: "19 0 obj\n", with: "19 1 obj\n")
        }
        return Data(text.utf8)
    }

    /// Hand-built outputs: hidden matching forms plus a visible substitute, or
    /// visible originals plus an added image. Each oracle obligation is probed.
    static func reviewOracleForgery(_ variant: String) -> Data {
        var values = reviewObjects("visible")
        values[0] = values[0].replacingOccurrences(of: "/Fields [10 0 R 16 0 R]", with: "/Fields [10 0 R]")
        values[2] = values[2].replacingOccurrences(of: "/Annots [14 0 R 15 0 R 16 0 R]", with: "/Annots [14 0 R]")
            .replacingOccurrences(of: "/Font << /F1 7 0 R >>", with: "/Font << /F1 7 0 R >> /XObject << /OriginalSquare 17 0 R /OriginalField 18 0 R /Substitute 19 0 R >>")
        var paint = "q " + (variant == "hidden-form" ? "0 0 0 0 re W n " : "0 g ") +
            "q 1 0 0 1 20 40 cm /OriginalSquare Do Q q 1 0 0 1 20 90 cm /OriginalField Do Q Q\n"
        if variant == "hidden-form" {
            // A distinct visible Form has identical pixels but different evidence.
            values.append(stream("% visible substitute\n0 g q 1 0 0 1 20 40 cm /S Do Q q 1 0 0 1 20 90 cm /T Do Q\n",
                dictionary: "/Type /XObject /Subtype /Form /BBox [0 0 300 300] /Resources << /XObject << /S 20 0 R /T 21 0 R >> >>"))
            values.append(values[16])
            values.append(values[17])
            // Make the visible copies structurally different without changing paint.
            values[19] = values[19].replacingOccurrences(of: "/Type /XObject", with: "/LDUPdfSubstitute true /Type /XObject")
            values[20] = values[20].replacingOccurrences(of: "/Type /XObject", with: "/LDUPdfSubstitute true /Type /XObject")
            paint += "/Substitute Do\n"
        } else if variant == "image-substitute" {
            values.append(stream("ff0000>\n", dictionary: "/Type /XObject /Subtype /Image /Width 1 /Height 1 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /ASCIIHexDecode"))
            paint += "q 60 0 0 25 20 40 cm /Substitute Do Q\n"
        } else {
            values[2] = values[2].replacingOccurrences(of: " /Substitute 19 0 R", with: "")
            values.append("null")
            paint += "q 60 0 0 25 20 40 cm BI /W 1 /H 1 /CS /RGB /BPC 8 /F /AHx ID ff0000> EI Q\n"
        }
        values[4] = stream("BT /F1 14 Tf 20 265 Td (E2 ORIGINAL FIRST) Tj ET\n0.2 0.6 0.3 rg 200 200 30 25 re f\n" + paint)
        return assemble(values)
    }

    /// New immutable, hand-serialized candidates only. Existing generators and
    /// the empty-clip forgery remain unchanged; original AP objects 17/18 and
    /// their own Resources are never edited. Wrapper Resources deliberately
    /// shadow the page name, proving local lookup versus inherited paint state.
    static func opacityOracleCandidate(state: String, placement: String = "page", substitute: Bool = true) -> Data {
        var values = reviewObjects("visible")
        let identity = "/Type /ExtGState /ca 1 /CA 1 /BM /Normal /SMask /None"
        let name = substitute ? "Hide" : "FXE1"
        let originals = "q 1 0 0 1 20 40 cm /OriginalSquare Do Q q 1 0 0 1 20 90 cm /OriginalField Do Q\n"
        let objects = "/OriginalSquare 17 0 R /OriginalField 18 0 R"
        values[0] = values[0].replacingOccurrences(of: "/Fields [10 0 R 16 0 R]", with: "/Fields [10 0 R]")
        values[2] = values[2].replacingOccurrences(of: "/Annots [14 0 R 15 0 R 16 0 R]", with: "/Annots [14 0 R]")
            .replacingOccurrences(of: "/Font << /F1 7 0 R >>", with: "/Font << /F1 7 0 R >> /XObject << \(objects) /Substitute 19 0 R /Wrapper 22 0 R >> " +
                "/ExtGState << /\(name) << \(placement == "nested" ? identity : state) >> >>")
        values.append(stream("% visible substitute\n0 g q 1 0 0 1 20 40 cm /S Do Q q 1 0 0 1 20 90 cm /T Do Q\n",
            dictionary: "/Type /XObject /Subtype /Form /BBox [0 0 300 300] /Resources << /XObject << /S 20 0 R /T 21 0 R >> >>"))
        values.append(values[16].replacingOccurrences(of: "/Type /XObject", with: "/LDUPdfSubstitute true /Type /XObject"))
        values.append(values[17].replacingOccurrences(of: "/Type /XObject", with: "/LDUPdfSubstitute true /Type /XObject"))
        let nested = placement == "nested" ? "q /\(name) gs\n\(originals)Q\n" : originals
        values.append(stream(nested, dictionary: "/Type /XObject /Subtype /Form /BBox [0 0 300 300] " +
            "/Resources << /XObject << \(objects) >> /ExtGState << /\(name) << \(placement == "nested" ? state : identity) >> >> >>"))
        values.append(stream("1 g 0 0 300 300 re f\n", dictionary: "/Type /XObject /Subtype /Form /BBox [0 0 300 300] " +
            "/Group << /S /Transparency /CS /DeviceGray >> /Resources << >>")) // 23: valid, unsupported soft mask
        let paint: String
        switch placement {
        case "inherited": paint = "q /\(name) gs /Wrapper Do Q\n"
        case "nested": paint = "q /Wrapper Do Q\n"
        default: paint = "q /\(name) gs\n\(originals)Q\n"
        }
        // Match the reference's restored page-default black before AP paint;
        // the original page's last green fill must not tint the field control.
        values[4] = stream("BT /F1 14 Tf 20 265 Td (E2 ORIGINAL FIRST) Tj ET\n0.2 0.6 0.3 rg 200 200 30 25 re f\n0 g\n" +
            paint + (substitute ? "/Substitute Do\n" : ""))
        return assemble(values)
    }

    static func requireOpacityOriginals(_ source: Data, _ output: Data, placement: String) throws {
        let before = try E2PlatformAudit(source), after = try E2PlatformAudit(output)
        var resources = try XCTUnwrap(after.dictionary(XCTUnwrap(after.document.page(at: 1)?.dictionary), "Resources"))
        if placement != "page" {
            let objects = try XCTUnwrap(after.dictionary(resources, "XObject"))
            var wrapper: CGPDFStreamRef?
            XCTAssertTrue(CGPDFDictionaryGetStream(objects, "Wrapper", &wrapper))
            resources = try XCTUnwrap(after.dictionary(XCTUnwrap(CGPDFStreamGetDictionary(XCTUnwrap(wrapper))), "Resources"))
        }
        let objects = try XCTUnwrap(after.dictionary(resources, "XObject"))
        for (id, name) in [("flatten-square", "OriginalSquare"), ("flatten-field", "OriginalField")] {
            var original: CGPDFStreamRef?
            XCTAssertTrue(name.withCString { CGPDFDictionaryGetStream(objects, $0, &original) })
            XCTAssertEqual(try E2StructuralEvidence.stream(E2StructuralEvidence.normalAppearance(before, id), depth: 0),
                try E2StructuralEvidence.stream(XCTUnwrap(original), depth: 0),
                "Original AP bytes/BBox/Matrix/Resources must stay exact inside the invoked child")
        }
    }

    /// Fresh hand-serialized oracle candidates; original AP objects 17/18,
    /// their resources and all old generators stay byte-for-byte unchanged.
    /// Wrapper 22 owns the originals; optional outer Form 23 invokes Wrapper.
    static func visibilityOracleCandidate(_ variant: String, nested: Bool = false, substitute: Bool = true) -> Data {
        var values = reviewObjects("visible")
        let originals = "q 1 0 0 1 20 40 cm /OriginalSquare Do Q q 1 0 0 1 20 90 cm /OriginalField Do Q\n"
        let objects = "/OriginalSquare 17 0 R /OriginalField 18 0 R"
        let imageResource = variant.hasPrefix("image") ? " /ProbeImage 25 0 R" : ""
        let optional = ["oc", "ocmd", "marked-resource", "marked-inline", "catalog", "image-oc"].contains(variant)
        if optional {
            values[0] = values[0].replacingOccurrences(of: "/Type /Catalog",
                with: "/Type /Catalog /OCProperties << /OCGs [24 0 R] /D << /BaseState /ON /OFF [24 0 R] >> >>")
        }
        values[0] = values[0].replacingOccurrences(of: "/Fields [10 0 R 16 0 R]", with: "/Fields [10 0 R]")
        values[2] = values[2].replacingOccurrences(of: "/Annots [14 0 R 15 0 R 16 0 R]", with: "/Annots [14 0 R]")
            .replacingOccurrences(of: "/Font << /F1 7 0 R >>",
                with: "/Font << /F1 7 0 R >> /XObject << /Wrapper 22 0 R /Container 23 0 R /Substitute 19 0 R\(imageResource) >> /Properties << /Hidden 24 0 R >>")
        values.append(stream("% visible substitute\n0 g q 1 0 0 1 20 40 cm /S Do Q q 1 0 0 1 20 90 cm /T Do Q\n",
            dictionary: "/Type /XObject /Subtype /Form /BBox [0 0 300 300] /Resources << /XObject << /S 20 0 R /T 21 0 R >> >>"))
        values.append(values[16].replacingOccurrences(of: "/Type /XObject", with: "/LDUPdfSubstitute true /Type /XObject"))
        values.append(values[17].replacingOccurrences(of: "/Type /XObject", with: "/LDUPdfSubstitute true /Type /XObject"))
        let entry: String
        switch variant {
        case "oc": entry = "/OC 24 0 R"
        case "ocmd": entry = "/OC << /Type /OCMD /OCGs [24 0 R] /P /AnyOn >>"
        case "group": entry = "/Group << /S /Transparency /I true /K true /CS /DeviceRGB >>"
        case "reference": entry = "/Ref << /F << /Type /Filespec /F (unavailable-reference.pdf) >> /Page 0 >>"
        case "unknown-form": entry = "/LDUPdfUnsupportedVisibility true"
        default: entry = ""
        }
        let prefix: String
        switch variant {
        case "marked-resource": prefix = "/OC /Hidden BDC\n"
        case "marked-inline": prefix = "/OC << /Type /OCMD /OCGs [24 0 R] /P /AnyOn >> BDC\n"
        case "property-list": prefix = "/Span << /MCID 0 >> BDC\n"
        case "unknown-bmc": prefix = "/Unknown BMC\n"
        case "artifact": prefix = "/Artifact BMC /Artifact BMC\n"
        default: prefix = ""
        }
        let suffix = prefix.isEmpty ? "" : variant == "artifact" ? "EMC EMC\n" : "EMC\n"
        let imagePaint = variant.hasPrefix("image") ? "q 10 0 0 10 270 270 cm /ProbeImage Do Q\n" : ""
        values.append(stream((nested ? prefix : "") + originals + (nested ? suffix + imagePaint : ""),
            dictionary: "/Type /XObject /Subtype /Form /FormType 1 /BBox [0 0 300 300] \(entry) " +
                "/Resources << /XObject << \(objects)\(imageResource) >> /Properties << /Hidden 24 0 R >> >>"))
        values.append(stream("/Wrapper Do\n", dictionary: "/Type /XObject /Subtype /Form /BBox [0 0 300 300] " +
            "/Resources << /XObject << /Wrapper 22 0 R >> >>"))
        values.append("<< /Type /OCG /Name (Hidden originals) >>")
        var imageDictionary = "/Type /XObject /Subtype /Image /Width 1 /Height 1 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /ASCIIHexDecode"
        var imageBytes = "ff0000>\n"
        switch variant {
        case "image-oc": imageDictionary += " /OC 24 0 R"
        case "image-mask": imageDictionary += " /Mask [255 255 0 0 0 0]"
        case "image-soft-mask": imageDictionary += " /SMask 26 0 R"
        case "image-stencil":
            imageDictionary = "/Type /XObject /Subtype /Image /Width 1 /Height 1 /ImageMask true /BitsPerComponent 1 /Filter /ASCIIHexDecode"
            imageBytes = "ff>\n"
        default: break
        }
        values.append(stream(imageBytes, dictionary: imageDictionary))
        values.append(stream("00>\n", dictionary: "/Type /XObject /Subtype /Image /Width 1 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /ASCIIHexDecode"))
        let invocation = nested ? "/Container Do\n" : prefix + "/Wrapper Do\n" + suffix + imagePaint
        values[4] = stream("BT /F1 14 Tf 20 265 Td (E2 ORIGINAL FIRST) Tj ET\n0.2 0.6 0.3 rg 200 200 30 25 re f\n0 g\n" +
            invocation + (substitute ? "/Substitute Do\n" : ""))
        return assemble(values)
    }

    static func requireVisibilityOriginals(_ source: Data, _ output: Data, nested: Bool) throws {
        let before = try E2PlatformAudit(source), after = try E2PlatformAudit(output)
        var resources = try XCTUnwrap(after.dictionary(XCTUnwrap(after.document.page(at: 1)?.dictionary), "Resources"))
        if nested {
            let objects = try XCTUnwrap(after.dictionary(resources, "XObject"))
            var container: CGPDFStreamRef?
            XCTAssertTrue(CGPDFDictionaryGetStream(objects, "Container", &container))
            resources = try XCTUnwrap(after.dictionary(XCTUnwrap(CGPDFStreamGetDictionary(XCTUnwrap(container))), "Resources"))
        }
        let objects = try XCTUnwrap(after.dictionary(resources, "XObject"))
        var wrapper: CGPDFStreamRef?
        XCTAssertTrue(CGPDFDictionaryGetStream(objects, "Wrapper", &wrapper))
        let local = try XCTUnwrap(after.dictionary(XCTUnwrap(CGPDFStreamGetDictionary(XCTUnwrap(wrapper))), "Resources"))
        let originals = try XCTUnwrap(after.dictionary(local, "XObject"))
        for (id, name) in [("flatten-square", "OriginalSquare"), ("flatten-field", "OriginalField")] {
            var original: CGPDFStreamRef?
            XCTAssertTrue(name.withCString { CGPDFDictionaryGetStream(originals, $0, &original) })
            XCTAssertEqual(try E2StructuralEvidence.stream(E2StructuralEvidence.normalAppearance(before, id), depth: 0),
                try E2StructuralEvidence.stream(XCTUnwrap(original), depth: 0),
                "Original nested AP bytes/BBox/Matrix/Resources must be exact BEFORE testing refusal")
        }
    }

    static func originalPDFKitMalformedFlattenInput() throws -> Data {
        try edit(seed()) { document in
            let page = try XCTUnwrap(document.page(at: 0))
            let square = annotation("flatten-square", .square, CGRect(x: 20, y: 40, width: 60, height: 25))
            square.color = .red; square.interiorColor = .yellow
            let field = widget("flatten-field", .text, CGRect(x: 20, y: 90, width: 120, height: 25))
            field.widgetStringValue = "FIXED VALUE"; field.font = .systemFont(ofSize: 12); field.fontColor = .black
            page.addAnnotation(square); page.addAnnotation(field)
        }
    }

    /// Controls for the survivor-only semantic evidence, independent of qpdf.
    static func survivorEvidenceInput(change: String = "") -> Data {
        var values = objects()
        switch change {
        case "byte": values[8] = stream("BT /F1 12 Tf 2 8 Td (kePt) Tj ET\n", dictionary: "/Type /XObject /Subtype /Form /BBox [0 0 100 25] /Resources << /Font << /F1 7 0 R >> >>")
        case "value": values[9] = values[9].replacingOccurrences(of: "/F 4", with: "/F 36")
        case "missing": values[9] = values[9].replacingOccurrences(of: "/V (kept)", with: "")
        case "ap-value": values[8] = values[8].replacingOccurrences(of: "/BBox [0 0 100 25]", with: "/BBox [0 0 101 25]")
        case "ap-missing": values[8] = values[8].replacingOccurrences(of: "/Type /XObject", with: "")
        case "encoding":
            let decoded = "BT /F1 12 Tf 2 8 Td (kept) Tj ET\n"
            let encoded = decoded.utf8.map { String(format: "%02x", $0) }.joined() + ">\n"
            values[8] = stream(encoded, dictionary: "/Filter /ASCIIHexDecode /DecodeParms null /Type /XObject /Subtype /Form /BBox [0 0 100 25] /Resources << /Font << /F1 7 0 R >> >>")
        default: break
        }
        return assemble(values)
    }

    static func requireSelectedVectorOverlay(_ bytes: Data) throws {
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        let document = try XCTUnwrap(CGPDFDocument(provider))
        XCTAssertEqual(document.numberOfPages, 1)
        let page = try XCTUnwrap(document.page(at: 1))
        let visible = try raster { $0.drawPDFPage(page) }, white = try raster { _ in }
        XCTAssertNotEqual(visible, white, "An empty overlay is not flattening")
        let outsideDifferences = try outsideSelectedPixelDifferences(visible, white,
            rectangles: [[20, 40, 80, 65], [20, 90, 140, 115]])
        XCTAssertEqual(outsideDifferences, 0, "Overlay contains unselected/base page ink")
        let parsed = try XCTUnwrap(PDFDocument(data: bytes))
        let text = try XCTUnwrap(parsed.page(at: 0)?.string)
        XCTAssertTrue(text.contains("FIXED VALUE")); XCTAssertFalse(text.contains("E2 ORIGINAL"))
        var seen: [CGPDFStreamRef] = []
        func check(_ resources: CGPDFDictionaryRef, depth: Int) throws {
            guard depth <= 16 else { throw OperationError(code: .resourceLimit) }
            var xobjects: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(resources, "XObject", &xobjects), let xobjects else { return }
            let keys = UnsafeMutablePointer<[String]>.allocate(capacity: 1); keys.initialize(to: [])
            defer { keys.deinitialize(count: 1); keys.deallocate() }
            CGPDFDictionaryApplyFunction(xobjects, { key, _, context in
                guard let context else { return }
                context.assumingMemoryBound(to: [String].self).pointee.append(String(cString: key))
            }, keys)
            guard keys.pointee.count <= 100 else { throw OperationError(code: .resourceLimit) }
            for key in keys.pointee {
                var stream: CGPDFStreamRef?
                XCTAssertTrue(key.withCString { CGPDFDictionaryGetStream(xobjects, $0, &stream) })
                let object = try XCTUnwrap(stream)
                if seen.contains(object) { continue }
                guard seen.count < 100 else { throw OperationError(code: .resourceLimit) }
                seen.append(object)
                let dictionary = try XCTUnwrap(CGPDFStreamGetDictionary(object))
                var subtype: UnsafePointer<CChar>?
                XCTAssertTrue(CGPDFDictionaryGetName(dictionary, "Subtype", &subtype))
                XCTAssertEqual(String(cString: try XCTUnwrap(subtype)), "Form", "Raster image XObjects must not replace vector appearances")
                var nested: CGPDFDictionaryRef?
                if CGPDFDictionaryGetDictionary(dictionary, "Resources", &nested), let nested { try check(nested, depth: depth + 1) }
            }
        }
        let root = try XCTUnwrap(page.dictionary)
        var resources: CGPDFDictionaryRef?
        XCTAssertTrue(CGPDFDictionaryGetDictionary(root, "Resources", &resources))
        try check(try XCTUnwrap(resources), depth: 0)
    }

    static func signed(docMDP: Int?) -> Data {
        var values = objects()
        values[0] = "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [10 0 R 15 0 R] >>" +
            (docMDP == nil ? "" : " /Perms << /DocMDP 16 0 R >>") + " >>"
        values[2] = values[2].replacingOccurrences(of: "/Annots [14 0 R]", with: "/Annots [14 0 R 15 0 R]")
        values.append("<< /Type /Annot /Subtype /Widget /FT /Sig /T (existing-signature) /NM (existing-signature) /Rect [20 40 160 70] /P 3 0 R /V 16 0 R >>")
        values.append("<< /Type /Sig /Filter /Adobe.PPKLite /SubFilter /adbe.pkcs7.detached /ByteRange [0 1 2 1] /Contents <3000>" +
            (docMDP.map { " /Reference [<< /TransformMethod /DocMDP /TransformParams << /P \($0) /V /1.2 >> >>]" } ?? "") + " >>")
        return assemble(values)
    }
    private static func stream(_ content: String, dictionary: String = "") -> String {
        "<< /Length \(content.utf8.count) \(dictionary) >>\nstream\n\(content)endstream"
    }
    private static func objects() -> [String] {
        let resources = "/Resources << /Font << /F1 7 0 R >> >>"
        return [
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [10 0 R] /DA (/F1 12 Tf 0 g) /DR << /Font << /F1 7 0 R >> >> >> >>",
            "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] \(resources) /Contents 5 0 R /Annots [14 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] \(resources) /Contents 6 0 R /Annots [10 0 R 11 0 R 12 0 R] >>",
            stream("BT /F1 14 Tf 20 265 Td (E2 ORIGINAL FIRST) Tj ET\n0.2 0.6 0.3 rg 200 200 30 25 re f\n"),
            stream("BT /F1 14 Tf 20 265 Td (E2 ORIGINAL SECOND) Tj ET\n0.7 0.2 0.4 rg 200 200 30 25 re f\n"),
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
            "<< /Title (E2 platform synthetic) /Author (Fixture generator) >>",
            stream("BT /F1 12 Tf 2 8 Td (kept) Tj ET\n", dictionary: "/Type /XObject /Subtype /Form /BBox [0 0 100 25] \(resources)"),
            "<< /Type /Annot /Subtype /Widget /FT /Tx /T (keep-field) /NM (keep-field) /V (kept) /Rect [20 40 120 65] /P 4 0 R /F 4 /AP << /N 9 0 R >> >>",
            "<< /Type /Annot /Subtype /Link /NM (keep-link) /Rect [20 150 160 170] /A << /S /URI /URI (https://example.invalid/e2-kept) >> >>",
            "<< /Type /Annot /Subtype /Stamp /NM (keep-stamp) /Rect [160 40 220 65] /F 4 /AP << /N 13 0 R >> >>",
            stream("0.1 0.3 0.9 rg 0 0 60 25 re f\n", dictionary: "/Type /XObject /Subtype /Form /BBox [0 0 60 25] /Resources << >>"),
            "<< /Type /Annot /Subtype /Text /NM (keep-note) /Contents (untouched comment) /Rect [250 150 270 170] /F 4 >>"
        ]
    }
    private static func assemble(_ objects: [String]) -> Data {
        var bytes = Data("%PDF-1.7\n".utf8), offsets = [0]
        for (index, object) in objects.enumerated() {
            offsets.append(bytes.count); bytes.append(Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8))
        }
        let xref = bytes.count
        bytes.append(Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8))
        for offset in offsets.dropFirst() { bytes.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        bytes.append(Data("trailer\n<< /Size \(objects.count + 1) /Root 1 0 R /Info 8 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return bytes
    }
}

/// New test-only independent AP/resource snapshot. It uses CoreGraphics decoded
/// bytes and every stream/dictionary property, never the producer's qpdf graph.
/// Page/Parent links are checked separately to avoid following whole-document
/// cycles while comparing an individual surviving annotation.
private nonisolated enum E2StructuralEvidence {
    static func keys(_ dictionary: CGPDFDictionaryRef) throws -> [String] {
        guard CGPDFDictionaryGetCount(dictionary) <= 256 else { throw OperationError(code: .resourceLimit) }
        let result = UnsafeMutablePointer<[String]>.allocate(capacity: 1); result.initialize(to: [])
        defer { result.deinitialize(count: 1); result.deallocate() }
        CGPDFDictionaryApplyFunction(dictionary, { key, _, context in
            guard let context else { return }
            context.assumingMemoryBound(to: [String].self).pointee.append(String(cString: key))
        }, result)
        return result.pointee.sorted()
    }
    static func dictionary(_ d: CGPDFDictionaryRef, depth: Int = 0) throws -> Data {
        guard depth < 32 else { throw OperationError(code: .resourceLimit) }
        var result = Data("dictionary{".utf8)
        for key in try keys(d) {
            var value: CGPDFObjectRef?
            XCTAssertTrue(key.withCString { CGPDFDictionaryGetObject(d, $0, &value) })
            let payload = try object(XCTUnwrap(value), depth: depth + 1)
            result.append(Data("\(key.utf8.count):\(key):\(payload.count):".utf8)); result.append(payload)
        }
        result.append(Data("}".utf8)); return result
    }
    static func stream(_ value: CGPDFStreamRef, depth: Int) throws -> Data {
        var format = CGPDFDataFormat.raw
        let decoded = try XCTUnwrap(CGPDFStreamCopyData(value, &format)) as Data
        XCTAssertEqual(format, .raw)
        guard decoded.count <= 8 * 1024 * 1024 else { throw OperationError(code: .resourceLimit) }
        var result = try dictionary(XCTUnwrap(CGPDFStreamGetDictionary(value)), depth: depth + 1)
        result.append(Data("stream:\(decoded.count):".utf8)); result.append(decoded); return result
    }
    static func object(_ value: CGPDFObjectRef, depth: Int) throws -> Data {
        guard depth < 32 else { throw OperationError(code: .resourceLimit) }
        switch CGPDFObjectGetType(value) {
        case .null: return Data("null".utf8)
        case .boolean:
            var x: CGPDFBoolean = 0; XCTAssertTrue(CGPDFObjectGetValue(value, .boolean, &x)); return Data("bool:\(x)".utf8)
        case .integer:
            var x: CGPDFInteger = 0; XCTAssertTrue(CGPDFObjectGetValue(value, .integer, &x)); return Data("int:\(x)".utf8)
        case .real:
            var x: CGPDFReal = 0; XCTAssertTrue(CGPDFObjectGetValue(value, .real, &x)); return Data("real:\(x)".utf8)
        case .name:
            var x: UnsafePointer<CChar>?; XCTAssertTrue(CGPDFObjectGetValue(value, .name, &x))
            return Data(("name:" + String(cString: try XCTUnwrap(x))).utf8)
        case .string:
            var x: CGPDFStringRef?; XCTAssertTrue(CGPDFObjectGetValue(value, .string, &x))
            let string = try XCTUnwrap(x), count = CGPDFStringGetLength(string)
            var result = Data("string:\(count):".utf8)
            if count > 0 { result.append(Data(bytes: try XCTUnwrap(CGPDFStringGetBytePtr(string)), count: count)) }
            return result
        case .array:
            var x: CGPDFArrayRef?; XCTAssertTrue(CGPDFObjectGetValue(value, .array, &x)); let array = try XCTUnwrap(x)
            guard CGPDFArrayGetCount(array) <= 1000 else { throw OperationError(code: .resourceLimit) }
            var result = Data("array[".utf8)
            for i in 0..<CGPDFArrayGetCount(array) {
                var child: CGPDFObjectRef?; XCTAssertTrue(CGPDFArrayGetObject(array, i, &child))
                let payload = try object(XCTUnwrap(child), depth: depth + 1)
                result.append(Data("\(payload.count):".utf8)); result.append(payload)
            }
            result.append(Data("]".utf8)); return result
        case .dictionary:
            var x: CGPDFDictionaryRef?; XCTAssertTrue(CGPDFObjectGetValue(value, .dictionary, &x))
            return try dictionary(XCTUnwrap(x), depth: depth + 1)
        case .stream:
            var x: CGPDFStreamRef?; XCTAssertTrue(CGPDFObjectGetValue(value, .stream, &x))
            return try stream(XCTUnwrap(x), depth: depth + 1)
        @unknown default: throw OperationError(code: .verificationFailed)
        }
    }
    static func annotation(_ audit: E2PlatformAudit, _ name: String) throws -> Data {
        let annotation = try audit.annotation(name)
        var result = Data()
        for key in try keys(annotation) where key != "P" && key != "Parent" {
            var value: CGPDFObjectRef?
            XCTAssertTrue(key.withCString { CGPDFDictionaryGetObject(annotation, $0, &value) })
            result.append(Data(key.utf8)); result.append(try object(XCTUnwrap(value), depth: 0))
        }
        return result
    }
    static func appearance(_ audit: E2PlatformAudit, _ name: String) throws -> Data {
        let ap = try XCTUnwrap(audit.dictionary(audit.annotation(name), "AP"))
        var normal: CGPDFStreamRef?; XCTAssertTrue(CGPDFDictionaryGetStream(ap, "N", &normal))
        return try stream(XCTUnwrap(normal), depth: 0)
    }
    static func overlayForms(_ bytes: Data) throws -> [Data] {
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData)), pdf = try XCTUnwrap(CGPDFDocument(provider))
        XCTAssertEqual(pdf.numberOfPages, 1)
        let page = try XCTUnwrap(pdf.page(at: 1)?.dictionary)
        var resources: CGPDFDictionaryRef?, forms: CGPDFDictionaryRef?
        XCTAssertTrue(CGPDFDictionaryGetDictionary(page, "Resources", &resources))
        guard CGPDFDictionaryGetDictionary(try XCTUnwrap(resources), "XObject", &forms), let forms else { return [] }
        return try keys(forms).map { key in
            var value: CGPDFStreamRef?; XCTAssertTrue(key.withCString { CGPDFDictionaryGetStream(forms, $0, &value) })
            return try stream(XCTUnwrap(value), depth: 0)
        }
    }
    // Stream-container-independent evidence is opt-in. Existing exact helpers
    // above are deliberately unchanged, including the diagnostic controls.
    static func semanticDictionary(_ d: CGPDFDictionaryRef, depth: Int = 0, excluding: Set<String> = []) throws -> Data {
        guard depth < 32 else { throw OperationError(code: .resourceLimit) }
        var result = Data("dictionary{".utf8)
        for key in try keys(d) where !excluding.contains(key) {
            var value: CGPDFObjectRef?
            XCTAssertTrue(key.withCString { CGPDFDictionaryGetObject(d, $0, &value) })
            let payload = try semanticObject(XCTUnwrap(value), depth: depth + 1)
            result.append(Data("\(key.utf8.count):\(key):\(payload.count):".utf8)); result.append(payload)
        }
        result.append(Data("}".utf8)); return result
    }
    static func semanticStream(_ value: CGPDFStreamRef, depth: Int = 0) throws -> Data {
        var format = CGPDFDataFormat.raw
        let decoded = try XCTUnwrap(CGPDFStreamCopyData(value, &format)) as Data
        guard format == .raw, decoded.count <= 8 * 1024 * 1024 else { throw OperationError(code: .verificationFailed) }
        var result = try semanticDictionary(XCTUnwrap(CGPDFStreamGetDictionary(value)), depth: depth + 1,
            excluding: ["Length", "Filter", "DecodeParms"])
        result.append(Data("stream:\(decoded.count):".utf8)); result.append(decoded); return result
    }
    static func semanticObject(_ value: CGPDFObjectRef, depth: Int) throws -> Data {
        guard depth < 32 else { throw OperationError(code: .resourceLimit) }
        switch CGPDFObjectGetType(value) {
        case .dictionary:
            var d: CGPDFDictionaryRef?; XCTAssertTrue(CGPDFObjectGetValue(value, .dictionary, &d))
            return try semanticDictionary(XCTUnwrap(d), depth: depth + 1)
        case .stream:
            var x: CGPDFStreamRef?; XCTAssertTrue(CGPDFObjectGetValue(value, .stream, &x))
            return try semanticStream(XCTUnwrap(x), depth: depth + 1)
        case .array:
            var x: CGPDFArrayRef?; XCTAssertTrue(CGPDFObjectGetValue(value, .array, &x)); let array = try XCTUnwrap(x)
            guard CGPDFArrayGetCount(array) <= 1000 else { throw OperationError(code: .resourceLimit) }
            var result = Data("array[".utf8)
            for i in 0..<CGPDFArrayGetCount(array) {
                var child: CGPDFObjectRef?; XCTAssertTrue(CGPDFArrayGetObject(array, i, &child))
                let payload = try semanticObject(XCTUnwrap(child), depth: depth + 1)
                result.append(Data("\(payload.count):".utf8)); result.append(payload)
            }
            result.append(Data("]".utf8)); return result
        default: return try object(value, depth: depth)
        }
    }
    static func semanticAnnotation(_ audit: E2PlatformAudit, _ name: String) throws -> Data {
        try E2AnnotationSemanticGraph(audit).evidence(names: [name])
    }
    static func normalAppearance(_ audit: E2PlatformAudit, _ id: String) throws -> CGPDFStreamRef {
        let annotation = try audit.annotation(id), ap = try XCTUnwrap(audit.dictionary(annotation, "AP"))
        var stream: CGPDFStreamRef?
        if CGPDFDictionaryGetStream(ap, "N", &stream), let stream { return stream }
        let states = try XCTUnwrap(audit.dictionary(ap, "N")), state = try XCTUnwrap(audit.name(annotation, "AS"))
        XCTAssertTrue(state.withCString { CGPDFDictionaryGetStream(states, $0, &stream) })
        return try XCTUnwrap(stream)
    }
    static func requireReviewSurvivors(_ source: Data, _ output: Data) throws {
        let before = try E2PlatformAudit(source), after = try E2PlatformAudit(output)
        let names = ["keep-note", "keep-link", "keep-stamp", "keep-field", "group-survivor"].filter { before.optionalAnnotation($0) != nil }
        // One graph for all roots also detects sharing changes between survivors.
        XCTAssertEqual(try E2AnnotationSemanticGraph(before).evidence(names: names),
            try E2AnnotationSemanticGraph(after).evidence(names: names),
            "Every unselected property, action target, alias, group value and decoded AP remains unchanged")
    }

    // Throwing predicate shared by the oracle and its negative controls.
    // CoreGraphics reports inline images at EI (CGPDFOperatorCallback docs).
    static func requireOutputDraws(_ source: Data, _ output: Data, selected: [String]) throws {
        let before = try E2PlatformAudit(source), after = try E2PlatformAudit(output)
        // No optional-content configuration evaluation is implemented here.
        // Check presence, including unsupported/null encodings, on BOTH sides.
        for audit in [before, after] {
            let catalog = try XCTUnwrap(audit.document.catalog)
            guard !((try keys(catalog)).contains("OCProperties")) else {
                throw OperationError(code: .verificationFailed)
            }
        }
        let sourcePage = try XCTUnwrap(before.document.page(at: 1)), outputPage = try XCTUnwrap(after.document.page(at: 1))
        let original = try E2DrawnStoredForms.inspect(sourcePage), actual = try E2DrawnStoredForms.inspect(outputPage)
        func noNew(_ old: [Data], _ new: [Data]) throws {
            var available: [Data: Int] = [:]
            for item in old { available[item, default: 0] += 1 }
            for item in new {
                guard available[item, default: 0] > 0 else { throw OperationError(code: .verificationFailed) }
                available[item, default: 0] -= 1
            }
        }
        try noNew(imageResources(sourcePage), imageResources(outputPage))
        try noNew(original.images, actual.images)
        try noNew(original.inlineImages, actual.inlineImages)
        for id in selected {
            let evidence = try semanticStream(normalAppearance(before, id)), rect = try before.rect(id)
            guard actual.draws.contains(where: { $0.evidence == evidence && $0.rect == rect && !$0.emptyClip && $0.visibilityProven }) else {
                throw OperationError(code: .verificationFailed)
            }
        }
    }

    private static func imageResources(_ page: CGPDFPage) throws -> [Data] {
        var images: [Data] = [], seen: [CGPDFStreamRef] = []
        func visit(_ resources: CGPDFDictionaryRef, _ depth: Int) throws {
            guard depth <= 16, seen.count <= 1000 else { throw OperationError(code: .resourceLimit) }
            var objects: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(resources, "XObject", &objects), let objects else { return }
            for key in try keys(objects) {
                var stream: CGPDFStreamRef?
                guard key.withCString({ CGPDFDictionaryGetStream(objects, $0, &stream) }), let stream,
                      let dictionary = CGPDFStreamGetDictionary(stream) else { throw OperationError(code: .verificationFailed) }
                if seen.contains(stream) { continue }; seen.append(stream)
                var subtype: UnsafePointer<CChar>?
                guard CGPDFDictionaryGetName(dictionary, "Subtype", &subtype), let subtype else {
                    throw OperationError(code: .verificationFailed)
                }
                if String(cString: subtype) == "Image" { images.append(try semanticStream(stream)) }
                else if String(cString: subtype) == "Form" {
                    var child: CGPDFDictionaryRef?
                    if CGPDFDictionaryGetDictionary(dictionary, "Resources", &child), let child { try visit(child, depth + 1) }
                }
            }
        }
        var node = page.dictionary
        for _ in 0..<32 {
            guard let dictionary = node else { return images }
            var resources: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources), let resources {
                try visit(resources, 0); return images
            }
            var parent: CGPDFDictionaryRef?
            node = CGPDFDictionaryGetDictionary(dictionary, "Parent", &parent) ? parent : nil
        }
        throw OperationError(code: .resourceLimit)
    }

    static func requireStoredFlatten(_ source: Data, _ output: Data,
                                     selected: [String] = ["flatten-square", "flatten-field"]) throws {
        try requireOutputDraws(source, output, selected: selected)
        let before = try E2PlatformAudit(source), after = try E2PlatformAudit(output)
        let drawn = try E2DrawnStoredForms.forms(try XCTUnwrap(after.document.page(at: 1)))
        var rectangles: [[Int]] = []
        for id in selected {
            let expected = try normalAppearance(before, id), rect = try before.rect(id)
            XCTAssertEqual(rect.count, 4)
            guard rect.count == 4, rect.allSatisfy({ $0.isFinite && $0.rounded() == $0 }) else {
                throw OperationError(code: .verificationFailed)
            }
            rectangles.append(rect.map(Int.init))
            let evidence = try semanticStream(expected)
            XCTAssertTrue(drawn.contains { $0.evidence == evidence && $0.rect == rect && !$0.emptyClip && $0.visibilityProven },
                "The selected original decoded AP/BBox/Matrix/resources must be a drawn Form at its annotation Rect under proven identity graphics state")
            XCTAssertNil(after.optionalAnnotation(id))
        }
        // Rebuild from the actual pre-flatten CGPDF graph, never from producer
        // output. A failure to build/parse the reference is a test failure.
        let reference = try E2StoredAPReference.build(source, selected: selected)
        let control = try E2PlatformAudit(reference)
        for id in selected {
            try E2StoredAPReference.requireOriginalAppearance(before, control, id: id)
        }
        XCTAssertEqual(try E2PlatformPDF.visible(reference, page: 0), try E2PlatformPDF.visible(output, page: 0),
            "Flatten must equal page-content draws of the exact stored APs, independent of selected-annotation presentation")
        XCTAssertEqual(try E2PlatformPDF.outsideSelectedPixelDifferences(E2PlatformPDF.visible(source, page: 0),
            E2PlatformPDF.visible(output, page: 0), rectangles: rectangles), 0,
            "All visible content, annotations ON, must be identical outside the original selection allowance")
        for page in 1..<before.document.numberOfPages {
            XCTAssertEqual(try E2PlatformPDF.visible(source, page: page), try E2PlatformPDF.visible(output, page: page))
        }
        try before.requireBaseOutsideSelectionEquals(after, rectangles: rectangles)
    }

    static func requireSurvivingGroup(_ audit: E2PlatformAudit) throws {
        let form = try XCTUnwrap(audit.dictionary(XCTUnwrap(audit.document.catalog), "AcroForm"))
        let roots = try XCTUnwrap(audit.array(form, "Fields")); XCTAssertEqual(CGPDFArrayGetCount(roots), 2)
        var group: CGPDFDictionaryRef?
        XCTAssertTrue(CGPDFArrayGetDictionary(roots, 1, &group)); let root = try XCTUnwrap(group)
        XCTAssertEqual(audit.string(root, "T"), "group-root"); XCTAssertEqual(audit.name(root, "FT"), "Tx")
        XCTAssertEqual(audit.string(root, "V"), "group definition value")
        var flags: CGPDFInteger = -1; XCTAssertTrue(CGPDFDictionaryGetInteger(root, "Ff", &flags)); XCTAssertEqual(flags, 0)
        let kids = try XCTUnwrap(audit.array(root, "Kids")); XCTAssertEqual(CGPDFArrayGetCount(kids), 1)
        var child: CGPDFDictionaryRef?; XCTAssertTrue(CGPDFArrayGetDictionary(kids, 0, &child))
        let survivor = try XCTUnwrap(child)
        XCTAssertEqual(audit.string(survivor, "T"), "group-survivor")
        XCTAssertEqual(audit.string(survivor, "V"), "sibling value")
        XCTAssertEqual(audit.dictionary(survivor, "Parent"), root)
        XCTAssertEqual(try audit.annotation("group-survivor"), survivor)
        XCTAssertNil(audit.optionalAnnotation("flatten-field")); XCTAssertNil(audit.optionalAnnotation("flatten-square"))
        XCTAssertFalse(try audit.fieldNames().contains("flatten-field"))
    }
}

/// Test-only semantic graph, independent of qpdf and the producer comparator.
/// IDs record first encounter of public CGPDF container handles, never PDF
/// object numbers or pointer values in the evidence. Repeated handles emit refs
/// rather than expanding cycles. All dictionary/action keys remain observable.
private nonisolated final class E2AnnotationSemanticGraph {
    let audit: E2PlatformAudit
    var pages: [CGPDFDictionaryRef: Int] = [:]
    var dictionaries: [CGPDFDictionaryRef: Int] = [:]
    var arrays: [CGPDFArrayRef: Int] = [:]
    var streams: [CGPDFStreamRef: Int] = [:]
    var fieldKids: [CGPDFDictionaryRef: [CGPDFDictionaryRef]] = [:]
    var fields: Set<CGPDFDictionaryRef> = []
    var selectedFields: Set<CGPDFDictionaryRef> = []
    var nextID = 0, visits = 0, decodedBytes = 0

    init(_ audit: E2PlatformAudit, selected: [String] = ["flatten-square", "flatten-field"]) throws {
        self.audit = audit
        for index in 1...audit.document.numberOfPages {
            let page = try XCTUnwrap(audit.document.page(at: index)?.dictionary)
            guard pages.updateValue(index, forKey: page) == nil else { throw OperationError(code: .verificationFailed) }
        }
        selectedFields = Set(selected.compactMap { audit.optionalAnnotation($0) })
        if let form = audit.dictionary(try XCTUnwrap(audit.document.catalog), "AcroForm"), let roots = audit.array(form, "Fields") {
            for field in try children(roots) { _ = try collectField(field, depth: 0) }
        }
    }
    private func children(_ array: CGPDFArrayRef) throws -> [CGPDFDictionaryRef] {
        guard CGPDFArrayGetCount(array) <= 1000 else { throw OperationError(code: .resourceLimit) }
        return try (0..<CGPDFArrayGetCount(array)).map { index in
            var child: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(array, index, &child) else { throw OperationError(code: .verificationFailed) }
            return try XCTUnwrap(child)
        }
    }
    private func collectField(_ field: CGPDFDictionaryRef, depth: Int) throws -> Bool {
        guard depth < 32, fields.count < 1000 else { throw OperationError(code: .resourceLimit) }
        guard fields.insert(field).inserted else { throw OperationError(code: .verificationFailed) }
        if selectedFields.contains(field) { return false }
        if let kids = audit.array(field, "Kids") {
            let kept = try children(kids).filter { try collectField($0, depth: depth + 1) }
            fieldKids[field] = kept
            return !kept.isEmpty
        }
        return true
    }
    private func check(_ depth: Int) throws {
        visits += 1
        guard depth < 64, visits <= 20000, nextID < 4096 else { throw OperationError(code: .resourceLimit) }
    }
    private func identifier() -> Int { nextID += 1; return nextID }
    private func append(_ payload: Data, to result: inout Data) throws {
        let length = Data("\(payload.count):".utf8)
        guard payload.count <= 32 * 1024 * 1024 - result.count - length.count else { throw OperationError(code: .resourceLimit) }
        result.append(length); result.append(payload)
    }
    func evidence(names: [String]) throws -> Data {
        var result = Data("survivor-graph{".utf8)
        for name in names.sorted() {
            try append(Data(name.utf8), to: &result)
            try append(dictionary(audit.annotation(name), depth: 0), to: &result)
        }
        if let form = audit.dictionary(try XCTUnwrap(audit.document.catalog), "AcroForm") {
            // The form's Fields edge changes by contract. Inherited defaults
            // remain part of this SAME graph, including shared font/resources.
            for key in ["DA", "DR"] {
                try append(Data(key.utf8), to: &result)
                var value: CGPDFObjectRef?
                if key.withCString({ CGPDFDictionaryGetObject(form, $0, &value) }) {
                    try append(object(XCTUnwrap(value), depth: 0), to: &result)
                } else { try append(Data("absent".utf8), to: &result) }
            }
        } else { try append(Data("no-acroform".utf8), to: &result) }
        result.append(Data("}".utf8)); return result
    }
    private func dictionary(_ d: CGPDFDictionaryRef, depth: Int, excluding: Set<String> = []) throws -> Data {
        try check(depth)
        // Page content/Annots change during flatten. Bind ANY incoming edge to
        // the actual document page identity, not a key-name exemption for /P.
        // The independent full-page/outside-selection oracles inspect its paint
        // and survivor roots inspect annotations. A wrong/clone page differs.
        if let index = pages[d] { return Data("page-reference:\(index)".utf8) }
        if let id = dictionaries[d] { return Data("dictionary-ref:\(id)".utf8) }
        let id = identifier(); dictionaries[d] = id
        var result = Data("dictionary:\(id){".utf8)
        for key in try E2StructuralEvidence.keys(d) where !excluding.contains(key) {
            try append(Data(key.utf8), to: &result)
            if key == "Kids", let kept = fieldKids[d] {
                // Project only the registered field owner's edited Kids edge.
                // Never omit Kids, Parent, or properties of a reachable target.
                // A different incoming edge to the original array is serialized
                // in full, so selected/action properties cannot disappear here.
                var payload = Data("retained-field-kids[".utf8)
                for child in kept { try append(dictionary(child, depth: depth + 1), to: &payload) }
                payload.append(Data("]".utf8)); try append(payload, to: &result)
            } else {
                var value: CGPDFObjectRef?
                guard key.withCString({ CGPDFDictionaryGetObject(d, $0, &value) }) else { throw OperationError(code: .verificationFailed) }
                try append(object(XCTUnwrap(value), depth: depth + 1), to: &result)
            }
        }
        result.append(Data("}".utf8)); return result
    }
    private func stream(_ stream: CGPDFStreamRef, depth: Int) throws -> Data {
        try check(depth)
        if let id = streams[stream] { return Data("stream-ref:\(id)".utf8) }
        let id = identifier(); streams[stream] = id
        var format = CGPDFDataFormat.raw
        let bytes = try XCTUnwrap(CGPDFStreamCopyData(stream, &format)) as Data
        guard format == .raw, bytes.count <= 8 * 1024 * 1024,
              bytes.count <= 32 * 1024 * 1024 - decodedBytes else { throw OperationError(code: .resourceLimit) }
        decodedBytes += bytes.count
        var result = Data("stream:\(id){".utf8)
        // Same opt-in decoded-container equivalence as semanticStream above;
        // every other stream key and every decoded byte remains significant.
        try append(dictionary(XCTUnwrap(CGPDFStreamGetDictionary(stream)), depth: depth + 1,
            excluding: ["Length", "Filter", "DecodeParms"]), to: &result)
        try append(bytes, to: &result); result.append(Data("}".utf8)); return result
    }
    private func object(_ value: CGPDFObjectRef, depth: Int) throws -> Data {
        try check(depth)
        switch CGPDFObjectGetType(value) {
        case .dictionary:
            var d: CGPDFDictionaryRef?
            guard CGPDFObjectGetValue(value, .dictionary, &d) else { throw OperationError(code: .verificationFailed) }
            return try dictionary(XCTUnwrap(d), depth: depth + 1)
        case .stream:
            var s: CGPDFStreamRef?
            guard CGPDFObjectGetValue(value, .stream, &s) else { throw OperationError(code: .verificationFailed) }
            return try stream(XCTUnwrap(s), depth: depth + 1)
        case .array:
            var a: CGPDFArrayRef?
            guard CGPDFObjectGetValue(value, .array, &a) else { throw OperationError(code: .verificationFailed) }
            let array = try XCTUnwrap(a)
            if let id = arrays[array] { return Data("array-ref:\(id)".utf8) }
            guard CGPDFArrayGetCount(array) <= 1000 else { throw OperationError(code: .resourceLimit) }
            let id = identifier(); arrays[array] = id
            var result = Data("array:\(id)[".utf8)
            for index in 0..<CGPDFArrayGetCount(array) {
                var child: CGPDFObjectRef?
                guard CGPDFArrayGetObject(array, index, &child) else { throw OperationError(code: .verificationFailed) }
                try append(object(XCTUnwrap(child), depth: depth + 1), to: &result)
            }
            result.append(Data("]".utf8)); return result
        default: return try E2StructuralEvidence.object(value, depth: 0)
        }
    }
}

/// Independent CoreGraphics content scan. Evidence is accepted only at a real
/// Do invocation; an unused matching resource cannot satisfy the oracle.
private nonisolated final class E2DrawnStoredForms {
    // visibilityProven covers the bounded gs/XObject/marked-content domain
    // below; the shared predicate separately refuses optional-content catalogs.
    // It proves neither complete glyph/clip coverage nor absence of overpaint.
    // Exact full-render equality is still required.
    struct Draw { let evidence: Data; let rect: [Double]; let emptyClip: Bool; let visibilityProven: Bool }
    var transform: CGAffineTransform
    var clip: CGRect?
    var stack: [(CGAffineTransform, CGRect?)] = []
    var rectangle: CGRect?
    var artifactDepth = 0
    var otherPath = false, pendingClip = false
    var images: [Data] = [], inlineImages: [Data] = []
    var draws: [Draw] = []
    var failure: (any Error)?
    let depth: Int
    init(transform: CGAffineTransform = .identity, depth: Int = 0, clip: CGRect? = nil) {
        self.transform = transform; self.depth = depth; self.clip = clip
    }
    static func numbers(_ d: CGPDFDictionaryRef, _ key: String, count: Int) throws -> [CGFloat] {
        var array: CGPDFArrayRef?
        guard key.withCString({ CGPDFDictionaryGetArray(d, $0, &array) }), let array,
              CGPDFArrayGetCount(array) == count else { throw OperationError(code: .verificationFailed) }
        return try (0..<count).map { i in
            var value: CGPDFReal = 0
            guard CGPDFArrayGetNumber(array, i, &value), value.isFinite else { throw OperationError(code: .verificationFailed) }
            return CGFloat(value)
        }
    }
    static func matrix(_ d: CGPDFDictionaryRef) throws -> CGAffineTransform {
        var object: CGPDFObjectRef?
        guard CGPDFDictionaryGetObject(d, "Matrix", &object) else { return .identity }
        let m = try numbers(d, "Matrix", count: 6)
        return CGAffineTransform(a: m[0], b: m[1], c: m[2], d: m[3], tx: m[4], ty: m[5])
    }
    private static func requireIdentityGraphicsState(_ dictionary: CGPDFDictionaryRef) throws {
        let keys = try E2StructuralEvidence.keys(dictionary)
        guard Set(keys).isSubset(of: ["Type", "ca", "CA", "BM", "SMask"]) else {
            throw OperationError(code: .verificationFailed)
        }
        for key in keys {
            if key == "ca" || key == "CA" {
                var alpha: CGPDFReal = 0
                guard key.withCString({ CGPDFDictionaryGetNumber(dictionary, $0, &alpha) }), alpha == 1 else {
                    throw OperationError(code: .verificationFailed)
                }
            } else {
                var name: UnsafePointer<CChar>?
                let expected = key == "Type" ? "ExtGState" : key == "BM" ? "Normal" : "None"
                guard key.withCString({ CGPDFDictionaryGetName(dictionary, $0, &name) }), let name,
                      String(cString: name) == expected else { throw OperationError(code: .verificationFailed) }
            }
        }
    }
    private static func requireOrdinaryXObject(_ dictionary: CGPDFDictionaryRef, form: Bool) throws {
        let keys = Set(try E2StructuralEvidence.keys(dictionary))
        let common: Set<String> = ["Type", "Subtype", "Length", "Filter", "DecodeParms", "Name", "Metadata", "StructParent"]
        let allowed = form ? common.union(["FormType", "BBox", "Matrix", "Resources", "PieceInfo",
            "LastModified", "StructParents", "LDUPdfSubstitute"]) :
            common.union(["Width", "Height", "ColorSpace", "BitsPerComponent", "Decode", "Interpolate", "Intent", "ImageMask", "ID"])
        // A bounded qualification domain, not a general PDF renderer. In
        // particular OC (OCG or OCMD), Group, Ref, OPI, PS and external stream
        // keys are unsupported on Forms; image Mask/SMask/SMaskInData/Alternates
        // and OC are unsupported too. Even benign values require review rather
        // than silently extending this proof. Metadata and the old substitute
        // fixture marker have no painting semantics and stay observable evidence.
        guard keys.isSubset(of: allowed) else { throw OperationError(code: .verificationFailed) }
        if keys.contains("Type") {
            var type: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(dictionary, "Type", &type), let type, String(cString: type) == "XObject" else {
                throw OperationError(code: .verificationFailed)
            }
        }
        if form, keys.contains("FormType") {
            var value: CGPDFInteger = 0
            guard CGPDFDictionaryGetInteger(dictionary, "FormType", &value), value == 1 else {
                throw OperationError(code: .verificationFailed)
            }
        }
        if !form, keys.contains("ImageMask") {
            var value: CGPDFBoolean = 1
            guard CGPDFDictionaryGetBoolean(dictionary, "ImageMask", &value), value == 0 else {
                throw OperationError(code: .verificationFailed)
            }
        }
    }
    static func forms(_ page: CGPDFPage) throws -> [Draw] {
        let stream = CGPDFContentStreamCreateWithPage(page)
        defer { CGPDFContentStreamRelease(stream) }
        let owner = E2DrawnStoredForms(); try owner.scan(stream); return owner.draws
    }
    static func inspect(_ page: CGPDFPage) throws -> E2DrawnStoredForms {
        let stream = CGPDFContentStreamCreateWithPage(page)
        defer { CGPDFContentStreamRelease(stream) }
        let owner = E2DrawnStoredForms(clip: page.getBoxRect(.mediaBox)); try owner.scan(stream); return owner
    }
    private static func callback(_ scanner: CGPDFScannerRef, _ info: UnsafeMutableRawPointer?, op: String) {
        guard let info else { CGPDFScannerStop(scanner); return }
        let owner = Unmanaged<E2DrawnStoredForms>.fromOpaque(info).takeUnretainedValue()
        do { try owner.apply(scanner, op: op) }
        catch { owner.failure = error; CGPDFScannerStop(scanner) }
    }
    private func scan(_ stream: CGPDFContentStreamRef) throws {
        guard depth <= 16 else { throw OperationError(code: .resourceLimit) }
        let table = try XCTUnwrap(CGPDFOperatorTableCreate())
        defer { CGPDFOperatorTableRelease(table) }
        CGPDFOperatorTableSetCallback(table, "q") { s, i in E2DrawnStoredForms.callback(s, i, op: "q") }
        CGPDFOperatorTableSetCallback(table, "Q") { s, i in E2DrawnStoredForms.callback(s, i, op: "Q") }
        CGPDFOperatorTableSetCallback(table, "cm") { s, i in E2DrawnStoredForms.callback(s, i, op: "cm") }
        CGPDFOperatorTableSetCallback(table, "gs") { s, i in E2DrawnStoredForms.callback(s, i, op: "gs") }
        CGPDFOperatorTableSetCallback(table, "BDC") { s, i in E2DrawnStoredForms.callback(s, i, op: "BDC") }
        CGPDFOperatorTableSetCallback(table, "BMC") { s, i in E2DrawnStoredForms.callback(s, i, op: "BMC") }
        CGPDFOperatorTableSetCallback(table, "EMC") { s, i in E2DrawnStoredForms.callback(s, i, op: "EMC") }
        CGPDFOperatorTableSetCallback(table, "Do") { s, i in E2DrawnStoredForms.callback(s, i, op: "Do") }
        CGPDFOperatorTableSetCallback(table, "re") { s, i in E2DrawnStoredForms.callback(s, i, op: "re") }
        CGPDFOperatorTableSetCallback(table, "W") { s, i in E2DrawnStoredForms.callback(s, i, op: "W") }
        CGPDFOperatorTableSetCallback(table, "W*") { s, i in E2DrawnStoredForms.callback(s, i, op: "W*") }
        CGPDFOperatorTableSetCallback(table, "n") { s, i in E2DrawnStoredForms.callback(s, i, op: "n") }
        CGPDFOperatorTableSetCallback(table, "m") { s, i in E2DrawnStoredForms.callback(s, i, op: "m") }
        CGPDFOperatorTableSetCallback(table, "l") { s, i in E2DrawnStoredForms.callback(s, i, op: "l") }
        CGPDFOperatorTableSetCallback(table, "c") { s, i in E2DrawnStoredForms.callback(s, i, op: "c") }
        CGPDFOperatorTableSetCallback(table, "v") { s, i in E2DrawnStoredForms.callback(s, i, op: "v") }
        CGPDFOperatorTableSetCallback(table, "y") { s, i in E2DrawnStoredForms.callback(s, i, op: "y") }
        CGPDFOperatorTableSetCallback(table, "h") { s, i in E2DrawnStoredForms.callback(s, i, op: "h") }
        CGPDFOperatorTableSetCallback(table, "S") { s, i in E2DrawnStoredForms.callback(s, i, op: "S") }
        CGPDFOperatorTableSetCallback(table, "s") { s, i in E2DrawnStoredForms.callback(s, i, op: "s") }
        CGPDFOperatorTableSetCallback(table, "f") { s, i in E2DrawnStoredForms.callback(s, i, op: "f") }
        CGPDFOperatorTableSetCallback(table, "F") { s, i in E2DrawnStoredForms.callback(s, i, op: "F") }
        CGPDFOperatorTableSetCallback(table, "f*") { s, i in E2DrawnStoredForms.callback(s, i, op: "f*") }
        CGPDFOperatorTableSetCallback(table, "B") { s, i in E2DrawnStoredForms.callback(s, i, op: "B") }
        CGPDFOperatorTableSetCallback(table, "B*") { s, i in E2DrawnStoredForms.callback(s, i, op: "B*") }
        CGPDFOperatorTableSetCallback(table, "b") { s, i in E2DrawnStoredForms.callback(s, i, op: "b") }
        CGPDFOperatorTableSetCallback(table, "b*") { s, i in E2DrawnStoredForms.callback(s, i, op: "b*") }
        CGPDFOperatorTableSetCallback(table, "EI") { s, i in E2DrawnStoredForms.callback(s, i, op: "EI") }
        let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(self).toOpaque())
        defer { CGPDFScannerRelease(scanner) }
        let success = CGPDFScannerScan(scanner)
        if let failure { throw failure }
        guard success, stack.isEmpty, artifactDepth == 0 else { throw OperationError(code: .verificationFailed) }
    }
    private func apply(_ scanner: CGPDFScannerRef, op: String) throws {
        switch op {
        case "q":
            guard stack.count < 64 else { throw OperationError(code: .resourceLimit) }; stack.append((transform, clip))
        case "Q": (transform, clip) = try XCTUnwrap(stack.popLast())
        case "BDC":
            // Property-bearing marked content can hide draws through /OC.
            // This qualification domain admits no BDC property lists; refuse
            // rather than partially evaluating OCG policies or unknown tags.
            throw OperationError(code: .verificationFailed)
        case "BMC":
            var tag: UnsafePointer<CChar>?
            guard CGPDFScannerPopName(scanner, &tag), let tag, String(cString: tag) == "Artifact" else {
                throw OperationError(code: .verificationFailed)
            }
            guard artifactDepth < 64 else { throw OperationError(code: .resourceLimit) }
            artifactDepth += 1
        case "EMC":
            guard artifactDepth > 0 else { throw OperationError(code: .verificationFailed) }
            artifactDepth -= 1
        case "gs":
            var name: UnsafePointer<CChar>?
            guard CGPDFScannerPopName(scanner, &name), let name,
                  let object = CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(scanner), "ExtGState", name) else {
                throw OperationError(code: .verificationFailed)
            }
            var dictionary: CGPDFDictionaryRef?
            guard CGPDFObjectGetValue(object, .dictionary, &dictionary), let dictionary else {
                throw OperationError(code: .verificationFailed)
            }
            // Fail closed at application, even if a later Q would restore it.
            // All admitted states are identity: page -> Form inheritance and
            // q/Q therefore preserve alpha=1, Normal blend and no soft mask.
            // Form Resources resolve names; they never reset inherited state.
            try Self.requireIdentityGraphicsState(dictionary)
        case "re":
            var values: [CGFloat] = []
            for _ in 0..<4 {
                var number: CGPDFReal = 0
                guard CGPDFScannerPopNumber(scanner, &number), number.isFinite else { throw OperationError(code: .verificationFailed) }
                values.insert(CGFloat(number), at: 0)
            }
            if rectangle != nil { otherPath = true }
            rectangle = CGRect(x: values[0], y: values[1], width: values[2], height: values[3]).standardized.applying(transform)
        case "m", "l", "c", "v", "y", "h": otherPath = true
        case "W", "W*":
            guard !otherPath, rectangle != nil else { throw OperationError(code: .verificationFailed) }
            pendingClip = true
        case "n", "S", "s", "f", "F", "f*", "B", "B*", "b", "b*":
            if pendingClip {
                let rect = try XCTUnwrap(rectangle)
                clip = clip.map { $0.intersection(rect) } ?? rect
            }
            rectangle = nil; otherPath = false; pendingClip = false
        case "EI":
            var stream: CGPDFStreamRef?
            guard CGPDFScannerPopStream(scanner, &stream), let stream else { throw OperationError(code: .verificationFailed) }
            guard inlineImages.count < 1000 else { throw OperationError(code: .resourceLimit) }
            inlineImages.append(try E2StructuralEvidence.semanticStream(stream))
        case "cm":
            var values = [CGFloat]()
            for _ in 0..<6 {
                var number: CGPDFReal = 0
                guard CGPDFScannerPopNumber(scanner, &number), number.isFinite else { throw OperationError(code: .verificationFailed) }
                values.insert(CGFloat(number), at: 0)
            }
            transform = CGAffineTransform(a: values[0], b: values[1], c: values[2], d: values[3], tx: values[4], ty: values[5]).concatenating(transform)
        case "Do":
            var name: UnsafePointer<CChar>?
            guard CGPDFScannerPopName(scanner, &name), let name,
                  let object = CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(scanner), "XObject", name) else {
                throw OperationError(code: .verificationFailed)
            }
            var stream: CGPDFStreamRef?
            guard CGPDFObjectGetValue(object, .stream, &stream), let stream,
                  let d = CGPDFStreamGetDictionary(stream) else { throw OperationError(code: .verificationFailed) }
            var subtype: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(d, "Subtype", &subtype), let subtype else { throw OperationError(code: .verificationFailed) }
            if String(cString: subtype) == "Image" {
                try Self.requireOrdinaryXObject(d, form: false)
                guard images.count < 1000 else { throw OperationError(code: .resourceLimit) }
                images.append(try E2StructuralEvidence.semanticStream(stream)); return
            }
            guard String(cString: subtype) == "Form" else { throw OperationError(code: .verificationFailed) }
            try Self.requireOrdinaryXObject(d, form: true)
            let matrix = try Self.matrix(d).concatenating(transform), b = try Self.numbers(d, "BBox", count: 4)
            let rect = CGRect(x: b[0], y: b[1], width: b[2] - b[0], height: b[3] - b[1]).applying(matrix)
            guard draws.count < 1000 else { throw OperationError(code: .resourceLimit) }
            var resources: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(d, "Resources", &resources), let resources else { throw OperationError(code: .verificationFailed) }
            let content = CGPDFContentStreamCreateWithStream(stream, resources, CGPDFScannerGetContentStream(scanner))
            defer { CGPDFContentStreamRelease(content) }
            let child = E2DrawnStoredForms(transform: matrix, depth: depth + 1, clip: clip.map { $0.intersection(rect) } ?? rect)
            try child.scan(content)
            guard draws.count + 1 + child.draws.count <= 1000 else { throw OperationError(code: .resourceLimit) }
            // Mark evidence only after the recursively scanned Form also proves
            // this restricted state domain; no hidden child draw is accepted.
            draws.append(Draw(evidence: try E2StructuralEvidence.semanticStream(stream),
                rect: [Double(rect.minX), Double(rect.minY), Double(rect.maxX), Double(rect.maxY)],
                emptyClip: clip.map { $0.intersection(rect).isEmpty } ?? rect.isEmpty, visibilityProven: true))
            draws += child.draws
            guard images.count + child.images.count <= 1000 && inlineImages.count + child.inlineImages.count <= 1000 else {
                throw OperationError(code: .resourceLimit)
            }
            images += child.images; inlineImages += child.inlineImages
        default: throw OperationError(code: .verificationFailed)
        }
    }
}

/// Test-only graph copy, using CGPDF and a tiny PDF serializer, not qpdf or a
/// PDFKit resave. Selected annotations are removed; their unchanged AP Forms
/// are invoked by page content. CoreGraphics rectangle/transform algebra maps
/// each AP's transformed BBox to its source Rect, retaining Form Matrix/clip
/// semantics without any selected-annotation consumer. Original page streams,
/// resources and unselected annotation graphs are copied by the same writer.
/// This oracle never reads producer output or replaces output-side AP evidence.
private nonisolated final class E2StoredAPReference {
    let audit: E2PlatformAudit
    let selected: Set<String>
    var dictionaries: [CGPDFDictionaryRef: Int] = [:]
    var streams: [CGPDFStreamRef: Int] = [:]
    var objects: [Data] = []
    var fieldArrays: [CGPDFArrayRef: [CGPDFDictionaryRef]] = [:]
    init(_ source: Data, selected: [String]) throws { audit = try E2PlatformAudit(source); self.selected = Set(selected) }
    private func isSelected(_ d: CGPDFDictionaryRef) -> Bool {
        audit.string(d, "NM").map(selected.contains) == true
    }
    private static func transformedBox(_ original: CGPDFStreamRef) throws -> CGRect {
        let dictionary = try XCTUnwrap(CGPDFStreamGetDictionary(original))
        let b = try E2DrawnStoredForms.numbers(dictionary, "BBox", count: 4)
        guard b[2] > b[0], b[3] > b[1] else { throw OperationError(code: .verificationFailed) }
        // Public CoreGraphics corner-envelope math, independent of qpdf's
        // annotation-placement helper.
        let box = CGRect(x: b[0], y: b[1], width: b[2] - b[0], height: b[3] - b[1])
            .applying(try E2DrawnStoredForms.matrix(dictionary))
        guard [box.minX, box.minY, box.maxX, box.maxY, box.width, box.height].allSatisfy(\.isFinite),
              box.width > 0, box.height > 0 else { throw OperationError(code: .verificationFailed) }
        return box
    }
    private static func number(_ value: CGFloat) throws -> String {
        let text = String(format: "%.12f", locale: Locale(identifier: "en_US_POSIX"), Double(value))
        // Bounded synthetic oracle: never silently round a geometry value.
        guard value.isFinite, Double(text) == Double(value) else { throw OperationError(code: .verificationFailed) }
        return text
    }
    private static func invocation(_ original: CGPDFStreamRef, rect: [Double], name: String) throws -> Data {
        guard rect.count == 4, rect.allSatisfy(\.isFinite), rect[2] > rect[0], rect[3] > rect[1] else {
            throw OperationError(code: .verificationFailed)
        }
        let box = try transformedBox(original)
        let target = CGRect(x: rect[0], y: rect[1], width: rect[2] - rect[0], height: rect[3] - rect[1])
        // Translate the transformed enclosure to zero, scale, then place at Rect.
        // The original Form applies its own Matrix; never apply it twice.
        let placement = CGAffineTransform(translationX: -box.minX, y: -box.minY)
            .concatenating(CGAffineTransform(scaleX: target.width / box.width, y: target.height / box.height))
            .concatenating(CGAffineTransform(translationX: target.minX, y: target.minY))
        let operands = try [placement.a, placement.b, placement.c, placement.d, placement.tx, placement.ty].map { try number($0) }
        return Data("q\n\(operands.joined(separator: " ")) cm\n/\(name) Do\nQ\n".utf8)
    }
    static func requireOriginalAppearance(_ before: E2PlatformAudit, _ reference: E2PlatformAudit, id: String) throws {
        XCTAssertNil(reference.optionalAnnotation(id))
        let evidence = try E2StructuralEvidence.semanticStream(E2StructuralEvidence.normalAppearance(before, id))
        let rect = try before.rect(id), draws = try E2DrawnStoredForms.forms(XCTUnwrap(reference.document.page(at: 1)))
        XCTAssertTrue(draws.contains { $0.evidence == evidence && $0.rect == rect && !$0.emptyClip },
            "Original decoded AP bytes/BBox/Matrix/resources must be invoked from reference page content at the source Rect")
    }
    private func children(_ array: CGPDFArrayRef) throws -> [CGPDFDictionaryRef] {
        guard CGPDFArrayGetCount(array) <= 1000 else { throw OperationError(code: .resourceLimit) }
        return try (0..<CGPDFArrayGetCount(array)).map { i in
            var child: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(array, i, &child) else { throw OperationError(code: .verificationFailed) }
            return try XCTUnwrap(child)
        }
    }
    private func retainField(_ d: CGPDFDictionaryRef, depth: Int) throws -> Bool {
        guard depth < 32 else { throw OperationError(code: .resourceLimit) }
        if isSelected(d) { return false }
        if let kids = audit.array(d, "Kids") {
            let kept = try children(kids).filter { try retainField($0, depth: depth + 1) }
            fieldArrays[kids] = kept
            return !kept.isEmpty
        }
        return true
    }
    static func build(_ source: Data, selected: [String]) throws -> Data {
        let writer = try E2StoredAPReference(source, selected: selected)
        let catalog = try XCTUnwrap(writer.audit.document.catalog)
        if let form = writer.audit.dictionary(catalog, "AcroForm"), let roots = writer.audit.array(form, "Fields") {
            writer.fieldArrays[roots] = try writer.children(roots).filter { try writer.retainField($0, depth: 0) }
        }
        let root = try writer.dictionaryReference(catalog, depth: 0)
        let info = try writer.audit.document.info.map { try writer.dictionaryReference($0, depth: 0) }
        var bytes = Data("%PDF-1.7\n".utf8), offsets = [0]
        for (i, object) in writer.objects.enumerated() {
            offsets.append(bytes.count); bytes.append(Data("\(i + 1) 0 obj\n".utf8)); bytes.append(object); bytes.append(Data("\nendobj\n".utf8))
        }
        let xref = bytes.count
        bytes.append(Data("xref\n0 \(offsets.count)\n0000000000 65535 f \n".utf8))
        for offset in offsets.dropFirst() { bytes.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        bytes.append(Data("trailer\n<< /Size \(offsets.count) /Root \(root)".utf8))
        if let info { bytes.append(Data(" /Info \(info)".utf8)) }
        bytes.append(Data(" >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        guard bytes.count <= 16 * 1024 * 1024 else { throw OperationError(code: .resourceLimit) }
        return bytes
    }
    private func name(_ value: String) throws -> String {
        guard value.utf8.allSatisfy({ $0 > 0 && $0 < 128 }) else { throw OperationError(code: .verificationFailed) }
        return "/" + value.utf8.map { String(format: "#%02X", $0) }.joined()
    }
    private func reserve() throws -> Int {
        guard objects.count < 2000 else { throw OperationError(code: .resourceLimit) }
        objects.append(Data()); return objects.count
    }
    private func dictionaryReference(_ d: CGPDFDictionaryRef, depth: Int) throws -> String {
        if let id = dictionaries[d] { return "\(id) 0 R" }
        let id = try reserve(); dictionaries[d] = id
        if audit.name(d, "Type") == "Page" { objects[id - 1] = try pageDictionary(d, depth: depth + 1) }
        else { objects[id - 1] = try dictionary(d, depth: depth + 1) }
        return "\(id) 0 R"
    }
    private func pageDictionary(_ page: CGPDFDictionaryRef, depth: Int) throws -> Data {
        let annotations = try audit.array(page, "Annots").map { try children($0) } ?? []
        let chosen = annotations.filter(isSelected)
        guard !chosen.isEmpty else { return try dictionary(page, depth: depth) }
        var node: CGPDFDictionaryRef? = page, resources: CGPDFDictionaryRef?
        for _ in 0..<32 {
            guard let current = node else { break }
            if audit.has(current, "Resources") { resources = try XCTUnwrap(audit.dictionary(current, "Resources")); break }
            node = audit.dictionary(current, "Parent")
        }
        let originalResources = try XCTUnwrap(resources)
        var resourceCopy = try dictionary(originalResources, depth: depth + 1, excluding: ["XObject"])
        resourceCopy.removeLast(2)
        let originalForms = audit.dictionary(originalResources, "XObject")
        guard !audit.has(originalResources, "XObject") || originalForms != nil else { throw OperationError(code: .verificationFailed) }
        var forms = try originalForms.map { try dictionary($0, depth: depth + 1) } ?? Data("<< >>".utf8)
        forms.removeLast(2)
        var paint = Data("Q\n".utf8) // Restore the state saved before the original page streams.
        for (index, annotation) in chosen.enumerated() {
            let name = "StoredAPReference\(index)", id = try XCTUnwrap(audit.string(annotation, "NM"))
            guard originalForms.map({ !audit.has($0, name) }) ?? true else { throw OperationError(code: .verificationFailed) }
            let ap = try E2StructuralEvidence.normalAppearance(audit, id)
            forms.append(Data(" /\(name) \(try streamReference(ap, depth: depth + 1))".utf8))
            paint.append(try Self.invocation(ap, rect: audit.rect(id), name: name))
        }
        forms.append(Data(" >>".utf8)); resourceCopy.append(Data(" /XObject ".utf8)); resourceCopy.append(forms)
        resourceCopy.append(Data(" >>".utf8))
        let prefix = try storeStream(Data("q\n".utf8), dictionary: Data("<< >>".utf8), id: reserve())
        let suffix = try storeStream(paint, dictionary: Data("<< >>".utf8), id: reserve())
        var contents = Data("[ \(prefix)".utf8)
        var original: CGPDFObjectRef?
        if CGPDFDictionaryGetObject(page, "Contents", &original), let original {
            if CGPDFObjectGetType(original) == .array {
                let array = try XCTUnwrap(audit.array(page, "Contents"))
                guard CGPDFArrayGetCount(array) <= 1000 else { throw OperationError(code: .resourceLimit) }
                for i in 0..<CGPDFArrayGetCount(array) {
                    var item: CGPDFObjectRef?
                    guard CGPDFArrayGetObject(array, i, &item), let item, CGPDFObjectGetType(item) == .stream else {
                        throw OperationError(code: .verificationFailed)
                    }
                    contents.append(Data(" ".utf8)); contents.append(try encode(item, depth: depth + 1))
                }
            } else {
                guard CGPDFObjectGetType(original) == .stream else { throw OperationError(code: .verificationFailed) }
                contents.append(Data(" ".utf8)); contents.append(try encode(original, depth: depth + 1))
            }
        }
        contents.append(Data(" \(suffix) ]".utf8))
        var value = try dictionary(page, depth: depth, excluding: ["Annots", "Resources", "Contents"])
        value.removeLast(2); value.append(Data(" /Annots [".utf8))
        for annotation in annotations where !isSelected(annotation) {
            value.append(Data(" \(try dictionaryReference(annotation, depth: depth + 1))".utf8))
        }
        value.append(Data(" ] /Resources ".utf8)); value.append(resourceCopy)
        value.append(Data(" /Contents ".utf8)); value.append(contents); value.append(Data(" >>".utf8))
        return value
    }
    private func dictionary(_ d: CGPDFDictionaryRef, depth: Int, excluding: Set<String> = []) throws -> Data {
        guard depth < 64 else { throw OperationError(code: .resourceLimit) }
        var result = Data("<<".utf8)
        for key in try E2StructuralEvidence.keys(d) where !excluding.contains(key) {
            var object: CGPDFObjectRef?
            guard key.withCString({ CGPDFDictionaryGetObject(d, $0, &object) }) else { throw OperationError(code: .verificationFailed) }
            result.append(Data(" \(try name(key)) ".utf8)); result.append(try encode(XCTUnwrap(object), depth: depth + 1))
        }
        result.append(Data(" >>".utf8)); return result
    }
    private func streamReference(_ stream: CGPDFStreamRef, depth: Int) throws -> String {
        if let id = streams[stream] { return "\(id) 0 R" }
        let id = try reserve(); streams[stream] = id
        var format = CGPDFDataFormat.raw
        let bytes = try XCTUnwrap(CGPDFStreamCopyData(stream, &format)) as Data
        guard format == .raw, bytes.count <= 8 * 1024 * 1024 else { throw OperationError(code: .verificationFailed) }
        let properties = try dictionary(XCTUnwrap(CGPDFStreamGetDictionary(stream)), depth: depth + 1,
            excluding: ["Length", "Filter", "DecodeParms"])
        return storeStream(bytes, dictionary: properties, id: id)
    }
    private func storeStream(_ bytes: Data, dictionary: Data, id: Int) -> String {
        var value = dictionary
        value.removeLast(2) // the serializer's closing >>, not stream bytes
        value.append(Data(" /Length \(bytes.count) >>\nstream\n".utf8)); value.append(bytes); value.append(Data("\nendstream".utf8))
        objects[id - 1] = value; return "\(id) 0 R"
    }
    private func encode(_ object: CGPDFObjectRef, depth: Int) throws -> Data {
        guard depth < 64 else { throw OperationError(code: .resourceLimit) }
        let result: String
        switch CGPDFObjectGetType(object) {
        case .null: result = "null"
        case .boolean:
            var value: CGPDFBoolean = 0; guard CGPDFObjectGetValue(object, .boolean, &value) else { throw OperationError(code: .verificationFailed) }
            result = value == 0 ? "false" : "true"
        case .integer:
            var value: CGPDFInteger = 0; guard CGPDFObjectGetValue(object, .integer, &value) else { throw OperationError(code: .verificationFailed) }
            result = String(value)
        case .real:
            var value: CGPDFReal = 0; guard CGPDFObjectGetValue(object, .real, &value), value.isFinite else { throw OperationError(code: .verificationFailed) }
            result = String(format: "%.12f", locale: Locale(identifier: "en_US_POSIX"), Double(value))
        case .name:
            var value: UnsafePointer<CChar>?; guard CGPDFObjectGetValue(object, .name, &value) else { throw OperationError(code: .verificationFailed) }
            result = try name(String(cString: XCTUnwrap(value)))
        case .string:
            var value: CGPDFStringRef?; guard CGPDFObjectGetValue(object, .string, &value) else { throw OperationError(code: .verificationFailed) }
            let string = try XCTUnwrap(value), count = CGPDFStringGetLength(string)
            let bytes = count == 0 ? Data() : Data(bytes: try XCTUnwrap(CGPDFStringGetBytePtr(string)), count: count)
            result = "<" + bytes.map { String(format: "%02x", $0) }.joined() + ">"
        case .dictionary:
            var value: CGPDFDictionaryRef?; guard CGPDFObjectGetValue(object, .dictionary, &value) else { throw OperationError(code: .verificationFailed) }
            result = try dictionaryReference(XCTUnwrap(value), depth: depth + 1)
        case .stream:
            var value: CGPDFStreamRef?; guard CGPDFObjectGetValue(object, .stream, &value) else { throw OperationError(code: .verificationFailed) }
            result = try streamReference(XCTUnwrap(value), depth: depth + 1)
        case .array:
            var value: CGPDFArrayRef?; guard CGPDFObjectGetValue(object, .array, &value) else { throw OperationError(code: .verificationFailed) }
            let array = try XCTUnwrap(value)
            guard CGPDFArrayGetCount(array) <= 1000 else { throw OperationError(code: .resourceLimit) }
            var data = Data("[".utf8)
            if let fields = fieldArrays[array] {
                for field in fields { data.append(Data(" \(try dictionaryReference(field, depth: depth + 1))".utf8)) }
            } else {
                for i in 0..<CGPDFArrayGetCount(array) {
                    var child: CGPDFObjectRef?
                    guard CGPDFArrayGetObject(array, i, &child) else { throw OperationError(code: .verificationFailed) }
                    data.append(Data(" ".utf8)); data.append(try encode(XCTUnwrap(child), depth: depth + 1))
                }
            }
            data.append(Data(" ]".utf8)); return data
        @unknown default: throw OperationError(code: .verificationFailed)
        }
        return Data(result.utf8)
    }
}

/// Independent, bounded inventory of the synthetic manifest's properties using
/// CoreGraphics, not PDFKit annotation getters. It does not replace or normalize
/// LDUPdfNativeStage.preservation; that complete comparator still gates each
/// real Foundation stage. Appearance payloads here remain decoded-byte exact.
private nonisolated final class E2PlatformAudit {
    let document: CGPDFDocument
    init(_ bytes: Data, password: String? = nil) throws {
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        document = try XCTUnwrap(CGPDFDocument(provider))
        if let password { XCTAssertTrue(password.withCString { document.unlockWithPassword($0) }) }
        XCTAssertTrue(document.isUnlocked); XCTAssertEqual(document.numberOfPages, 2)
        guard document.isUnlocked, document.numberOfPages == 2 else { throw OperationError(code: .verificationFailed) }
    }
    func has(_ dictionary: CGPDFDictionaryRef, _ key: String) -> Bool {
        var value: CGPDFObjectRef?
        return key.withCString { CGPDFDictionaryGetObject(dictionary, $0, &value) }
    }
    func name(_ dictionary: CGPDFDictionaryRef, _ key: String) -> String? {
        var value: UnsafePointer<CChar>?
        guard key.withCString({ CGPDFDictionaryGetName(dictionary, $0, &value) }), let value else { return nil }
        return String(cString: value)
    }
    func string(_ dictionary: CGPDFDictionaryRef, _ key: String) -> String? {
        var value: CGPDFStringRef?
        guard key.withCString({ CGPDFDictionaryGetString(dictionary, $0, &value) }), let value,
              let text = CGPDFStringCopyTextString(value) else { return nil }
        return text as String
    }
    func dictionary(_ parent: CGPDFDictionaryRef, _ key: String) -> CGPDFDictionaryRef? {
        var value: CGPDFDictionaryRef?
        guard key.withCString({ CGPDFDictionaryGetDictionary(parent, $0, &value) }) else { return nil }
        return value
    }
    func array(_ parent: CGPDFDictionaryRef, _ key: String) -> CGPDFArrayRef? {
        var value: CGPDFArrayRef?
        guard key.withCString({ CGPDFDictionaryGetArray(parent, $0, &value) }) else { return nil }
        return value
    }
    private func dictionaries(_ array: CGPDFArrayRef) throws -> [CGPDFDictionaryRef] {
        guard CGPDFArrayGetCount(array) <= 100 else { throw OperationError(code: .resourceLimit) }
        return try (0..<CGPDFArrayGetCount(array)).map { index in
            var value: CGPDFDictionaryRef?
            XCTAssertTrue(CGPDFArrayGetDictionary(array, index, &value)); return try XCTUnwrap(value)
        }
    }
    private func annotations() -> [CGPDFDictionaryRef] {
        var result: [CGPDFDictionaryRef] = []
        for index in 1...document.numberOfPages {
            guard let page = document.page(at: index), let root = page.dictionary, let values = array(root, "Annots") else { continue }
            guard CGPDFArrayGetCount(values) <= 100 else { XCTFail("Fixture annotation inventory exceeded its bound"); return [] }
            for item in 0..<CGPDFArrayGetCount(values) {
                var dictionary: CGPDFDictionaryRef?
                guard CGPDFArrayGetDictionary(values, item, &dictionary), let dictionary else {
                    XCTFail("Saved annotation array contains a non-dictionary"); return []
                }
                result.append(dictionary)
            }
        }
        return result
    }
    func optionalAnnotation(_ id: String) -> CGPDFDictionaryRef? {
        let matches = annotations().filter { string($0, "NM") == id }
        XCTAssertLessThanOrEqual(matches.count, 1); return matches.first
    }
    func annotation(_ id: String) throws -> CGPDFDictionaryRef { try XCTUnwrap(optionalAnnotation(id), "Missing saved annotation \(id)") }
    func text(_ id: String, _ key: String) throws -> String? { string(try annotation(id), key) }
    func rect(_ id: String) throws -> [Double] { try numbers(try XCTUnwrap(array(try annotation(id), "Rect"))) }
    private func numbers(_ values: CGPDFArrayRef) throws -> [Double] {
        guard CGPDFArrayGetCount(values) <= 100 else { throw OperationError(code: .resourceLimit) }
        return try (0..<CGPDFArrayGetCount(values)).map { index in
            var number: CGPDFReal = 0
            guard CGPDFArrayGetNumber(values, index, &number) else { throw OperationError(code: .verificationFailed) }
            return Double(number)
        }
    }
    private func strings(_ values: CGPDFArrayRef) throws -> [String] {
        guard CGPDFArrayGetCount(values) <= 100 else { throw OperationError(code: .resourceLimit) }
        return try (0..<CGPDFArrayGetCount(values)).flatMap { index -> [String] in
            var text: CGPDFStringRef?
            if CGPDFArrayGetString(values, index, &text), let text, let value = CGPDFStringCopyTextString(text) { return [value as String] }
            var nested: CGPDFArrayRef?
            guard CGPDFArrayGetArray(values, index, &nested), let nested, CGPDFArrayGetCount(nested) == 2 else {
                throw OperationError(code: .verificationFailed)
            }
            return try (0..<2).map { i in
                var text: CGPDFStringRef?
                guard CGPDFArrayGetString(nested, i, &text), let text, let value = CGPDFStringCopyTextString(text) else {
                    throw OperationError(code: .verificationFailed)
                }
                return value as String
            }
        }
    }
    private func payload(_ stream: CGPDFStreamRef) throws -> Data {
        var format = CGPDFDataFormat.raw
        let data = try XCTUnwrap(CGPDFStreamCopyData(stream, &format))
        XCTAssertEqual(format, .raw, "These fixtures require decoded operator streams")
        return data as Data
    }
    func appearance(_ id: String) throws -> [String: Data] {
        let ap = try XCTUnwrap(dictionary(try annotation(id), "AP"))
        var normal: CGPDFStreamRef?
        if CGPDFDictionaryGetStream(ap, "N", &normal), let normal { return ["N": try payload(normal)] }
        let states = try XCTUnwrap(dictionary(ap, "N"))
        let keys = UnsafeMutablePointer<[String]>.allocate(capacity: 1); keys.initialize(to: [])
        defer { keys.deinitialize(count: 1); keys.deallocate() }
        CGPDFDictionaryApplyFunction(states, { key, _, context in
            guard let context else { return }; context.assumingMemoryBound(to: [String].self).pointee.append(String(cString: key))
        }, keys)
        var result: [String: Data] = [:]
        for key in keys.pointee.sorted() {
            var value: CGPDFStreamRef?
            XCTAssertTrue(key.withCString { CGPDFDictionaryGetStream(states, $0, &value) })
            result[key] = try payload(try XCTUnwrap(value))
        }
        return result
    }
    func requireAppearance(_ id: String) throws {
        let values = try appearance(id); XCTAssertFalse(values.isEmpty); XCTAssertTrue(values.values.allSatisfy { !$0.isEmpty })
    }
    private func fieldRoots() throws -> [CGPDFDictionaryRef] {
        let catalog = try XCTUnwrap(document.catalog), form = try XCTUnwrap(dictionary(catalog, "AcroForm"))
        return try dictionaries(try XCTUnwrap(array(form, "Fields")))
    }
    private func fields() throws -> [CGPDFDictionaryRef] {
        var remaining = try fieldRoots(), output: [CGPDFDictionaryRef] = []
        while !remaining.isEmpty {
            let field = remaining.removeFirst()
            guard output.count < 100, !output.contains(where: { $0 == field }) else { throw OperationError(code: .unsupportedContent) }
            output.append(field)
            if let kids = array(field, "Kids") { remaining += try dictionaries(kids) }
        }
        return output
    }
    func fieldNames() throws -> [String] { try fields().compactMap { string($0, "T") } }
    func requireField(named fieldName: String, type: String) throws {
        let matches = try fields().filter { string($0, "T") == fieldName }
        XCTAssertEqual(matches.count, 1, "A named field must be reachable through AcroForm.Fields")
        XCTAssertEqual(name(try XCTUnwrap(matches.first), "FT"), type)
    }
    func requireForms(changed: Bool) throws {
        for (id, type) in [("new-text", "Tx"), ("new-check", "Btn"), ("new-choice", "Ch")] {
            try requireField(named: id, type: type); try requireAppearance(id)
        }
        XCTAssertEqual(try text("new-text", "V"), changed ? "after value" : "before")
        XCTAssertEqual(try text("new-text", "DV"), "default")
        XCTAssertEqual(try rect("new-text"), changed ? [25, 45, 150, 70] : [20, 40, 140, 65])
        let check = try annotation("new-check"), choice = try annotation("new-choice")
        XCTAssertEqual(name(check, "V"), changed ? "Yes" : "Off"); XCTAssertEqual(name(check, "AS"), changed ? "Yes" : "Off")
        XCTAssertEqual(string(choice, "V"), changed ? "b" : "a")
        XCTAssertEqual(try strings(try XCTUnwrap(array(choice, "Opt"))), ["a", "Alpha", "b", "Beta"])
    }
    func requireRadio(selected: String) throws {
        let groups = try fieldRoots().filter { string($0, "T") == "radio-group" }
        XCTAssertEqual(groups.count, 1, "Two unrelated same-name fields are not a radio group")
        let group = try XCTUnwrap(groups.first)
        XCTAssertEqual(name(group, "FT"), "Btn"); XCTAssertEqual(name(group, "V"), selected)
        var flags: CGPDFInteger = 0; XCTAssertTrue(CGPDFDictionaryGetInteger(group, "Ff", &flags))
        XCTAssertNotEqual(flags & (1 << 15), 0); XCTAssertEqual(flags & (1 << 25), 0)
        let kids = try dictionaries(try XCTUnwrap(array(group, "Kids"))); XCTAssertEqual(kids.count, 2)
        var on = 0
        for (index, value) in ["Alpha", "Beta"].enumerated() {
            let widget = try annotation("radio-\(index)")
            XCTAssertTrue(kids.contains(widget), "Both widgets must belong to the same field")
            XCTAssertEqual(dictionary(widget, "Parent"), group)
            XCTAssertEqual(name(widget, "AS"), value == selected ? value : "Off")
            if name(widget, "AS") != "Off" { on += 1 }
            let appearances = try appearance("radio-\(index)")
            XCTAssertNotNil(appearances["Off"]); XCTAssertNotNil(appearances[value])
        }
        XCTAssertEqual(on, 1)
    }
    func requireThread(reply: String) throws {
        let parent = try annotation("thread-parent"), child = try annotation("thread-reply"), popup = try annotation("thread-popup")
        XCTAssertEqual(string(parent, "Contents"), "parent comment"); XCTAssertEqual(string(child, "Contents"), reply)
        XCTAssertEqual(dictionary(child, "IRT"), parent, "IRT must be an actual indirect dictionary relationship")
        XCTAssertEqual(dictionary(parent, "Popup"), popup); XCTAssertEqual(dictionary(popup, "Parent"), parent)
        XCTAssertEqual(name(popup, "Subtype"), "Popup"); try requireAppearance("thread-parent"); try requireAppearance("thread-reply")
    }
    func basePixels(page index: Int) throws -> Data {
        let page = try XCTUnwrap(document.page(at: index + 1))
        return try E2PlatformPDF.raster { $0.drawPDFPage(page) }
    }
    func requireBaseOutsideSelectionEquals(_ other: E2PlatformAudit, rectangles: [[Int]]) throws {
        let a = try basePixels(page: 0), b = try other.basePixels(page: 0)
        let difference = try E2PlatformPDF.outsideSelectedPixelDifferences(a, b, rectangles: rectangles)
        XCTAssertEqual(difference, 0, "Untargeted base page pixels changed")
    }
    static func untouched(_ before: Data, _ after: Data, password: String? = nil) throws {
        let a = try Self(before, password: password), b = try Self(after, password: password)
        XCTAssertEqual(try a.basePixels(page: 1), try b.basePixels(page: 1))
        for key in ["Title", "Author"] {
            XCTAssertEqual(a.string(try XCTUnwrap(a.document.info), key), b.string(try XCTUnwrap(b.document.info), key))
        }
        for id in ["keep-note", "keep-link", "keep-stamp", "keep-field"] {
            let left = try a.annotation(id), right = try b.annotation(id)
            XCTAssertEqual(try a.rect(id), try b.rect(id))
            for key in ["Subtype", "FT", "AS"] { XCTAssertEqual(a.name(left, key), b.name(right, key)) }
            for key in ["NM", "T", "Contents", "V"] { XCTAssertEqual(a.string(left, key), b.string(right, key)) }
            var l: CGPDFInteger = 0, r: CGPDFInteger = 0
            for key in ["F", "Ff"] {
                l = 0; r = 0
                XCTAssertEqual(key.withCString { CGPDFDictionaryGetInteger(left, $0, &l) },
                    key.withCString { CGPDFDictionaryGetInteger(right, $0, &r) }); XCTAssertEqual(l, r)
            }
            XCTAssertEqual(a.has(left, "AP"), b.has(right, "AP"))
            if a.has(left, "AP") { XCTAssertEqual(try a.appearance(id), try b.appearance(id), "Untouched appearance payload changed") }
        }
        let leftLink = try XCTUnwrap(a.dictionary(try a.annotation("keep-link"), "A"))
        let rightLink = try XCTUnwrap(b.dictionary(try b.annotation("keep-link"), "A"))
        XCTAssertEqual(a.name(leftLink, "S"), b.name(rightLink, "S")); XCTAssertEqual(a.string(leftLink, "URI"), b.string(rightLink, "URI"))
        try b.requireField(named: "keep-field", type: "Tx")
        let doc = try XCTUnwrap(PDFDocument(data: after))
        if let password { XCTAssertTrue(doc.unlock(withPassword: password)) }
        for (index, token) in ["E2 ORIGINAL FIRST", "E2 ORIGINAL SECOND"].enumerated() {
            let page = try XCTUnwrap(doc.page(at: index))
            XCTAssertTrue(page.string?.contains(token) == true); XCTAssertEqual(page.rotation, 0)
            XCTAssertEqual(page.bounds(for: .mediaBox), CGRect(x: 0, y: 0, width: 300, height: 300))
        }
    }
}

/// Same descriptor path as FoundationStageTests.withFiles/StageTestFiles; those
/// helpers are file-private, so this test owns a small independent fixture lease.
private nonisolated struct E2PlatformFiles: Sendable {
    let root: URL, source: FileHandle, stage: FileHandle, bytes: Data
    let transport: WorkerTransportRequest, manifest: PageManifest
    func request(_ phase: FoundationStagePhase = .roundTrip) -> FoundationStageRequest {
        FoundationStageRequest(transport: transport, manifest: manifest, phase: phase)
    }
    func readStage() async throws -> Data { try await read(stage) }
    func readSource() async throws -> Data { try await read(source) }
    private func read(_ handle: FileHandle) async throws -> Data {
        try await Task.detached {
            var info = stat(); guard fstat(handle.fileDescriptor, &info) == 0, info.st_size >= 0,
                info.st_size <= WorkerTransportCodec.maximumStageBytes else { throw OperationError(code: .verificationFailed) }
            if info.st_size == 0 { return Data() }
            return try FoundationStageHostIO.read(handle, limit: info.st_size)
        }.value
    }
    func close() async throws {
        try await Task.detached {
            var firstError: (any Error)?
            do { try source.close() } catch { firstError = error }
            do { try stage.close() } catch { if firstError == nil { firstError = error } }
            do { try FileManager.default.removeItem(at: root) } catch { if firstError == nil { firstError = error } }
            if let firstError { throw firstError }
        }.value
    }
    static func create(_ bytes: Data) async throws -> Self {
        try await Task.detached {
            let root = try physicalTestTemporaryDirectory().appendingPathComponent("T017-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            var inputFD: Int32 = -1, stageFD: Int32 = -1
            do {
                let input = root.appendingPathComponent("source.pdf"), output = root.appendingPathComponent("private.pdf")
                guard FileManager.default.createFile(atPath: input.path, contents: bytes, attributes: [.posixPermissions: 0o600]) else {
                    throw OperationError(code: .verificationFailed)
                }
                inputFD = Darwin.open(input.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
                stageFD = Darwin.open(output.path, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
                guard inputFD >= 0, stageFD >= 0 else { throw OperationError(code: .verificationFailed) }
                func identity(_ fd: Int32) throws -> Data {
                    var info = stat(); guard fstat(fd, &info) == 0 else { throw OperationError(code: .verificationFailed) }
                    return FoundationStageHostIO.identity(info)
                }
                let pages = [PageID(rawValue: UUID()), PageID(rawValue: UUID())]
                let session = SessionID(rawValue: UUID()), revision = RevisionID(rawValue: UUID())
                let operation = OperationRequest(operationID: UUID(), sessionID: session, expectedRevisionID: revision,
                    command: .foundationRoundTrip(regenerating: OrderedPageRange(pageIDs: pages)), idempotencyKey: UUID())
                let hash = E2PlatformPDF.hash(bytes)
                let descriptor = WorkerSourceDescriptor(operationID: operation.operationID, sessionID: session,
                    revision: RevisionBinding(revisionID: revision, contentHash: hash),
                    identity: SourceIdentity(resourceIdentifier: try identity(inputFD), contentHash: hash), byteCount: Int64(bytes.count))
                return Self(root: root, source: FileHandle(fileDescriptor: inputFD, closeOnDealloc: false),
                    stage: FileHandle(fileDescriptor: stageFD, closeOnDealloc: false), bytes: bytes,
                    transport: WorkerTransportRequest(schemaVersion: 1, operation: operation, sources: [descriptor],
                        stage: WorkerStageDescriptor(stageID: UUID(), resourceIdentifier: try identity(stageFD), byteLimit: WorkerTransportCodec.maximumStageBytes)),
                    manifest: PageManifest(pageIDs: pages))
            } catch {
                if inputFD >= 0 { _ = Darwin.close(inputFD) }; if stageFD >= 0 { _ = Darwin.close(stageFD) }
                try? FileManager.default.removeItem(at: root); throw error
            }
        }.value
    }
}
#endif

#if DEBUG
extension PlatformQualificationTests {
    func testT079ExistingStructuralWriterWithAbsentID() async throws {
        try await trialT079ExistingStructuralWriter(authoredIDs: nil)
    }

    func testT079ExistingStructuralWriterWithAuthoredIDs() async throws {
        try await trialT079ExistingStructuralWriter(authoredIDs: [
            Data(repeating: 0xa1, count: 16), Data(repeating: 0xb2, count: 16)
        ])
    }

    private func trialT079ExistingStructuralWriter(authoredIDs: [Data]?) async throws {
        let label = authoredIDs == nil ? "absent-id" : "authored-ids"
        let name = "T079-corrective-\(label)"
        let source = T079StructuralTrial.source(ids: authoredIDs)
        retain(source, name: "\(name)-before")
        let sourceHash = E2PlatformPDF.hash(source)
        let archivedHash = authoredIDs == nil
            ? "6bb1c0e11d2d8b2d089ad6418f6123caca53df8e39c9a91caf865681d272d425"
            : "4cdeb4dc5dc4f441264dfbccb2b49898c4576ec20a0c0183b6e96efd2833d62f"
        XCTAssertEqual(sourceHash, archivedHash)

        var report = ["Before: \(source.count) bytes, SHA-256 \(sourceHash)",
                      "Source matches archived bytes: \(sourceHash == archivedHash)"]
        defer {
            retain(Data(report.joined(separator: "\n").utf8), name: "\(name)-report", type: "public.plain-text")
        }
        let output: Data
        var rawPassed = false
        var nativePassed = false
        do {
            let response = try await runT079CorrectiveWriter(source)
            let decoded = try PropertyListSerialization.propertyList(from: response, options: [], format: nil)
            let evidence = try XCTUnwrap(decoded as? [String: Any])
            let raw = try XCTUnwrap(evidence["raw"] as? Data)
            let candidate = evidence["candidate"] as? Data
            report.append("Raw writer: \(raw.count) bytes, SHA-256 \(E2PlatformPDF.hash(raw))")
            retain(raw, name: "\(name)-raw-writer")
            if let candidate {
                retain(candidate, name: "\(name)-after")
                report.append("After: \(candidate.count) bytes, SHA-256 \(E2PlatformPDF.hash(candidate))")
            }
            do {
                let rawInventory = try T079StructuralTrial.inventory(raw)
                report += rawInventory.lines(prefix: "Raw writer")
                rawPassed = rawInventory.hasCleanRetainedGraph && rawInventory.hasValidID
                    && raw.range(of: source) == nil
                report.append("Raw writer independently accounts for all retained objects and bytes: \(rawPassed)")
                XCTAssertTrue(rawPassed, "Raw writer failed independent accounting before ID restoration.")
            } catch {
                report.append("Raw writer lexical inventory failed: \(error)")
                XCTFail("T079 raw writer lexical inventory unavailable: \(error)")
            }
            if let failure = evidence["failure"] as? String {
                report.append("Native refusal: \(failure)")
                XCTFail("T079 corrective writer refused: \(failure)")
            }
            nativePassed = evidence["failure"] == nil
            output = try XCTUnwrap(candidate, "No restored candidate. See the raw writer attachment when available.")
        } catch {
            report.append("Harness failed to obtain a final candidate (\(error))")
            throw error
        }

        var sourceCalibrated = false
        var lexicalProfilePassed = false
        do {
            let before = try T079StructuralTrial.inventory(source)
            let expectedID = authoredIDs.map { T035PDFValue.array($0.map { .string($0) }) }
            sourceCalibrated = before.id == expectedID && before.hasInfo && before.infoObjectCount == 1
                && before.unaccountedObjects == 0 && before.infoMatches && before.graphMatches
                && before.trailerMatches && before.commentsMatch && before.canariesPresent
            report += before.lines(prefix: "Source")
            let after = try T079StructuralTrial.inventory(output)
            let idMatches = after.id == before.id
            let containsOriginal = output.range(of: source) != nil
            lexicalProfilePassed = after.qualifies(asRewriteOf: before) && !containsOriginal
            report += after.lines(prefix: "Candidate")
            report.append("Both ordered ID byte strings and ID presence match: \(idMatches)")
            report.append("Candidate contains the entire original byte sequence: \(containsOriginal)")
        } catch {
            report.append("Lexical inventory failed: \(error)")
            XCTFail("T079 bounded lexical inventory unavailable: \(error)")
        }

        var readbackPassed = false
        do {
            let before = try T079StructuralTrial.reopen(source)
            let after = try T079StructuralTrial.reopen(output)
            let geometryMatches = before.media == after.media && before.crop == after.crop
                && before.rotation == after.rotation
            let selectionMatches = before.selection == after.selection
            let pixelsMatch = before.pixels == after.pixels
            readbackPassed = before.hasAuthoredInfo && !after.hasInfo && geometryMatches
                && selectionMatches && pixelsMatch
            report += ["Core Graphics source Info calibrated: \(before.hasAuthoredInfo)",
                       "Core Graphics candidate Info present: \(after.hasInfo)",
                       "Geometry matches: \(geometryMatches)", "Selection bounds match: \(selectionMatches)",
                       "Raster matches: \(pixelsMatch), SHA-256 \(E2PlatformPDF.hash(after.pixels))"]
        } catch {
            report.append("Native reopen/readback failed: \(error)")
            XCTFail("T079 native readback unavailable: \(error)")
        }

        let strictProfilePassed = sourceHash == archivedHash && sourceCalibrated
            && rawPassed && nativePassed && lexicalProfilePassed && readbackPassed
        report += ["Harness: attached exact source, raw writer output, and final candidate",
                   "Source lexical controls pass: \(sourceCalibrated)", "Strict profile passes: \(strictProfilePassed)"]
        XCTAssertTrue(strictProfilePassed, "Corrective writer failed the strict metadata-only profile. See \(name) attachments.")
    }

    func testT079CorrectiveWriterRefusesSharedInfo() async throws {
        let source = T079StructuralTrial.source(ids: nil, sharedInfo: true)
        retain(source, name: "T079-corrective-shared-info-before")
        let syntax = try T035PDFSyntax(source)
        let key = syntax.key
        let info = try XCTUnwrap(syntax.trailer[key("Info")])
        let page = try syntax.object(.init(object: 3, generation: 0))
        let pageFields = try syntax.dictionary(page)
        let resources = try syntax.dictionary(try XCTUnwrap(pageFields[key("Resources")]))
        let fonts = try syntax.dictionary(try XCTUnwrap(resources[key("Font")]))
        XCTAssertEqual(fonts[key("Shared")], info)
        do {
            _ = try await runT079CorrectiveWriter(source)
            XCTFail("The writer must refuse before detaching a shared Info object.")
        } catch {
            let refusal = error as NSError
            XCTAssertEqual(refusal.domain, "LDUPdf.Stage")
            XCTAssertEqual(refusal.code, 5)
            XCTAssertEqual(refusal.localizedDescription, "T079 Info object has another incoming reference")
        }
    }

    func testT079CorrectiveWriterRefusesUnreferencedNonInfoObject() async throws {
        let source = T079StructuralTrial.source(ids: nil, extraUnreferencedObject: true)
        retain(source, name: "T079-corrective-unreferenced-non-info-before")
        let inventory = try T079StructuralTrial.inventory(source)
        XCTAssertTrue(inventory.hasInfo && inventory.infoMatches && inventory.canariesPresent)
        XCTAssertTrue(inventory.graphMatches && inventory.trailerMatches && inventory.commentsMatch)
        XCTAssertEqual(inventory.infoObjectCount, 1)
        XCTAssertEqual(inventory.unaccountedObjects, 1)

        do {
            _ = try await runT079CorrectiveWriter(source)
            XCTFail("The writer must refuse at the source reachability check before writing.")
        } catch {
            let refusal = error as NSError
            XCTAssertEqual(refusal.domain, "LDUPdf.Stage")
            XCTAssertEqual(refusal.code, 5)
            XCTAssertEqual(refusal.localizedDescription,
                "T079 non-Info physical object is outside the retained role graph")
        }
    }

    func testT079IndependentVerifierRejectsInfoResidueAndSecondIDDrift() throws {
        let firstID = Data(repeating: 0xa1, count: 16)
        let secondID = Data(repeating: 0xb2, count: 16)
        let ids = [firstID, secondID]
        let before = try T079StructuralTrial.inventory(T079StructuralTrial.source(ids: ids))
        let clean = T079StructuralTrial.source(ids: ids, info: .absent)
        let cleanInventory = try T079StructuralTrial.inventory(clean)
        XCTAssertTrue(cleanInventory.qualifies(asRewriteOf: before))
        retain(clean, name: "T079-verifier-clean-control")

        for (label, mode) in [("resurrected-info", T079StructuralTrial.Info.referenced), ("orphan-info", .orphan)] {
            let tampered = T079StructuralTrial.source(ids: ids, info: mode)
            retain(tampered, name: "T079-verifier-\(label)")
            let inventory = try T079StructuralTrial.inventory(tampered)
            XCTAssertEqual(inventory.id, before.id)
            XCTAssertTrue(inventory.graphMatches && inventory.trailerMatches && inventory.commentsMatch)
            XCTAssertEqual(inventory.infoObjectCount, 1)
            XCTAssertEqual(inventory.hasInfo, mode == .referenced)
            XCTAssertEqual(inventory.unaccountedObjects, mode == .orphan ? 1 : 0)
            XCTAssertFalse(inventory.qualifies(asRewriteOf: before))
        }

        var changedSecondID = secondID
        changedSecondID[changedSecondID.startIndex] ^= 1
        let tamperedID = T079StructuralTrial.source(ids: [firstID, changedSecondID], info: .absent)
        retain(tamperedID, name: "T079-verifier-second-id-one-bit-drift")
        let fingerprint = try T079StructuralTrial.inventory(tamperedID)
        XCTAssertEqual(fingerprint.id, .array([.string(firstID), .string(changedSecondID)]))
        XCTAssertNotEqual(fingerprint.id, before.id)
        XCTAssertFalse(fingerprint.hasInfo || fingerprint.canariesPresent)
        XCTAssertEqual(fingerprint.infoObjectCount, 0)
        XCTAssertEqual(fingerprint.unaccountedObjects, 0)
        XCTAssertTrue(fingerprint.graphMatches && fingerprint.trailerMatches && fingerprint.commentsMatch)
        XCTAssertFalse(fingerprint.qualifies(asRewriteOf: cleanInventory))
    }

    private func runT079CorrectiveWriter(_ source: Data) async throws -> Data {
        try await work {
            try NativeExecutionLane.queue.sync {
                try LDUPdfNativeStage.perturbReaderOutlineQualification(source, mode: "t079MetadataOnlyFullRewrite")
            }
        }
    }
}

/// Authored classic-xref controls and a complete inventory of their five retained
/// objects. Only object numbering and xref bookkeeping may change.
@MainActor private enum T079StructuralTrial {
    private static let title = "T079DetachedTitleCanary"
    private static let producer = "T079DetachedProducerCanary"
    private static let visibleText = "T079 retained text"
    private static let content = "q 0.2 0.4 0.8 rg 22 20 31 12 re f Q\nBT /F1 14 Tf 0 g 20 58 Td (\(visibleText)) Tj ET"
    private static let media = CGRect(x: 0, y: 0, width: 200, height: 100)
    private static let crop = CGRect(x: 4, y: 6, width: 192, height: 88)

    enum Info { case referenced, orphan, absent }

    static func source(ids: [Data]?, info: Info = .referenced, sharedInfo: Bool = false,
                       extraUnreferencedObject: Bool = false) -> Data {
        let shared = sharedInfo ? " /Shared 6 0 R" : ""
        var objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Count 1 /Kids [3 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 100] /CropBox [4 6 196 94] " +
                "/Resources << /Font << /F1 5 0 R\(shared) >> >> /Contents 4 0 R >>",
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>"
        ]
        if info != .absent {
            objects.append("<< /Title (\(title)) /Producer (\(producer)) >>")
        }
        if extraUnreferencedObject {
            objects.append("<< /Type /Font /Subtype /Type1 /BaseFont /Courier /Encoding /WinAnsiEncoding >>")
        }
        let size = objects.count + 1
        var bytes = Data("%PDF-1.4\n".utf8)
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(bytes.count)
            bytes.append(contentsOf: "\(index + 1) 0 obj\n\(object)\nendobj\n".utf8)
        }
        let start = bytes.count
        bytes.append(contentsOf: "xref\n0 \(size)\n0000000000 65535 f \n".utf8)
        for offset in offsets {
            bytes.append(contentsOf: "\(String(format: "%010d", offset)) 00000 n \n".utf8)
        }
        let idEntry = ids.map { " /ID [\($0.map { "<\(hex($0))>" }.joined(separator: " "))]" } ?? ""
        let infoEntry = info == .referenced ? " /Info 6 0 R" : ""
        bytes.append(contentsOf: "trailer\n<< /Size \(size) /Root 1 0 R\(infoEntry)\(idEntry) >>\nstartxref\n\(start)\n%%EOF\n".utf8)
        return bytes
    }

    struct Inventory {
        let id: T035PDFValue?
        let hasInfo: Bool
        let infoObjectCount: Int
        let infoMatches: Bool
        let unaccountedObjects: Int
        let graphMatches: Bool
        let trailerMatches: Bool
        let commentsMatch: Bool
        let canariesPresent: Bool

        var hasCleanRetainedGraph: Bool {
            !hasInfo && infoObjectCount == 0 && unaccountedObjects == 0
                && graphMatches && trailerMatches && commentsMatch && !canariesPresent
        }

        var hasValidID: Bool {
            guard let id else { return true }
            guard case .array(let values) = id, values.count == 2 else { return false }
            return values.allSatisfy {
                if case .string = $0 { return true }
                return false
            }
        }

        func qualifies(asRewriteOf before: Inventory) -> Bool {
            id == before.id && hasCleanRetainedGraph
        }

        func lines(prefix: String) -> [String] {
            let idDescription: String
            switch id {
            case nil: idDescription = "absent"
            case .some(.array(let values)):
                idDescription = "[" + values.map {
                    if case .string(let bytes) = $0 { return T079StructuralTrial.hex(bytes) }
                    return "<non-string>"
                }.joined(separator: ", ") + "]"
            default: idDescription = "present, non-array"
            }
            return [
                "\(prefix) trailer ID: \(idDescription); Info key present: \(hasInfo)",
                "\(prefix) exact authored Info dictionaries in live xref: \(infoObjectCount)",
                "\(prefix) objects outside retained graph and trailer Info: \(unaccountedObjects)",
                "\(prefix) retained graph, other trailer keys, and comments match: \(graphMatches), \(trailerMatches), \(commentsMatch)",
                "\(prefix) raw metadata canary present: \(canariesPresent)"
            ]
        }
    }

    static func inventory(_ bytes: Data) throws -> Inventory {
        let pdf = try T035PDFSyntax(bytes)
        let d = pdf.key
        let sizeValue = try XCTUnwrap(pdf.trailer[d("Size")])
        let size = try XCTUnwrap(pdf.integer(sizeValue))
        // T035PDFSyntax accounts for all bytes outside comments and requires a
        // contiguous classic table. Both fixtures and this writer use gen 0.
        guard (2...16).contains(size) else { throw OperationError(code: .verificationFailed) }
        var objects: [T035PDFReference: T035PDFValue] = [:]
        for number in 1..<size {
            let ref = T035PDFReference(object: number, generation: 0)
            objects[ref] = try pdf.object(ref)
        }
        let info = pdf.trailer[d("Info")]
        let expectedInfo = dict(["Title": .string(d(title)), "Producer": .string(d(producer))])
        let infoRef = reference(info)
        let (graphMatches, retained) = retainedGraph(root: pdf.root, objects: objects)
        let accounted = retained.union(infoRef.map { [$0] } ?? [])
        return Inventory(id: pdf.trailer[d("ID")], hasInfo: info != nil,
            infoObjectCount: objects.values.filter { $0 == expectedInfo }.count,
            infoMatches: infoRef.flatMap { objects[$0] } == expectedInfo,
            unaccountedObjects: Set(objects.keys).subtracting(accounted).count,
            graphMatches: graphMatches,
            trailerMatches: Set(pdf.trailer.keys).isSubset(of: Set(["Size", "Root", "Info", "ID"].map(d))),
            commentsMatch: commentsMatch(bytes),
            canariesPresent: [title, producer].contains { canary in
                let encodings: [Data?] = [d(canary), canary.data(using: .utf16BigEndian),
                                          canary.data(using: .utf16LittleEndian)]
                return encodings.compactMap { $0 }.contains { bytes.range(of: $0) != nil }
            })
    }

    private static func retainedGraph(root: T035PDFValue, objects: [T035PDFReference: T035PDFValue])
        -> (Bool, Set<T035PDFReference>) {
        func entries(_ ref: T035PDFReference) -> [Data: T035PDFValue]? {
            if case .some(.dictionary(let values)) = objects[ref] { return values }
            return nil
        }
        let key = { (s: String) in Data(s.utf8) }
        guard let catalog = reference(root), let catalogEntries = entries(catalog),
              let pages = reference(catalogEntries[key("Pages")]), let tree = entries(pages),
              case .some(.array(let kids)) = tree[key("Kids")], kids.count == 1,
              let page = reference(kids[0]), let fields = entries(page),
              let stream = reference(fields[key("Contents")]),
              case .some(.dictionary(let resources)) = fields[key("Resources")],
              case .some(.dictionary(let fonts)) = resources[key("Font")],
              let font = reference(fonts[key("F1")]) else { return (false, []) }

        let retained: Set<T035PDFReference> = [catalog, pages, page, stream, font]
        let expectedCatalog = dict(["Type": name("Catalog"), "Pages": .reference(pages)])
        let expectedTree = dict(["Type": name("Pages"), "Count": .number("1"), "Kids": .array([.reference(page)])])
        let expectedPage = dict(["Type": name("Page"), "Parent": .reference(pages),
            "MediaBox": .array(["0", "0", "200", "100"].map(T035PDFValue.number)),
            "CropBox": .array(["4", "6", "196", "94"].map(T035PDFValue.number)),
            "Resources": dict(["Font": dict(["F1": .reference(font)])]), "Contents": .reference(stream)])
        let expectedFont = dict(["Type": name("Font"), "Subtype": name("Type1"),
            "BaseFont": name("Helvetica"), "Encoding": name("WinAnsiEncoding")])
        let expectedStream = T035PDFValue.stream([key("Length"): .number(String(content.utf8.count))], key(content))
        let matches = retained.count == 5
            && objects[catalog] == expectedCatalog && objects[pages] == expectedTree
            && objects[page] == expectedPage && objects[font] == expectedFont && objects[stream] == expectedStream
        return (matches, retained)
    }

    private static func reference(_ value: T035PDFValue?) -> T035PDFReference? {
        if case .some(.reference(let ref)) = value { return ref }
        return nil
    }

    private static func dict(_ values: [String: T035PDFValue]) -> T035PDFValue {
        .dictionary(Dictionary(uniqueKeysWithValues: values.map { (Data($0.key.utf8), $0.value) }))
    }

    private static func name(_ value: String) -> T035PDFValue { .name(Data(value.utf8)) }
    private nonisolated static func hex(_ bytes: Data) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func commentsMatch(_ bytes: Data) -> Bool {
        // The fixture grammar contains no percent bytes in retained objects.
        // Allow only the PDF header, optional binary marker, and final EOF.
        let lines = bytes.split(separator: 10, omittingEmptySubsequences: false)
        guard lines.count > 2, lines[0] == Data("%PDF-1.4".utf8),
              lines[lines.count - 2] == Data("%%EOF".utf8), lines.last?.isEmpty == true else { return false }
        return lines.dropFirst().dropLast(2).enumerated().allSatisfy { index, line in
            if index == 0, line.first == 37, line.count == 5 {
                return line.dropFirst().allSatisfy { $0 >= 128 }
            }
            return !line.contains(37)
        }
    }

    struct Readback {
        let hasInfo: Bool
        let hasAuthoredInfo: Bool
        let media: CGRect
        let crop: CGRect
        let rotation: Int32
        let selection: CGRect
        let pixels: Data
    }

    static func reopen(_ bytes: Data) throws -> Readback {
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        let document = try XCTUnwrap(CGPDFDocument(provider))
        let page = try XCTUnwrap(document.page(at: 1))
        let pdf = try XCTUnwrap(PDFDocument(data: bytes))
        let native = try XCTUnwrap(pdf.page(at: 0))
        let selection = try XCTUnwrap(native.selection(for: NSRange(location: 0, length: visibleText.utf16.count)))
        guard document.numberOfPages == 1, pdf.pageCount == 1, !document.isEncrypted,
              page.getBoxRect(.mediaBox) == media, page.getBoxRect(.cropBox) == crop, page.rotationAngle == 0,
              native.string?.trimmingCharacters(in: .newlines) == visibleText,
              selection.string == visibleText, !selection.bounds(for: native).isEmpty else {
            throw OperationError(code: .verificationFailed)
        }
        let info = document.info
        let infoMatches = info.map { dictionary in
            [("Title", title), ("Producer", producer)].allSatisfy { key, expected in
                var value: CGPDFStringRef?
                return CGPDFDictionaryGetString(dictionary, key, &value)
                    && value.flatMap { CGPDFStringCopyTextString($0) }.map { $0 as String } == expected
            }
        } ?? false
        let pixels = try E2PlatformPDF.raster { $0.drawPDFPage(page) }
        let blank = try E2PlatformPDF.raster { _ in }
        guard pixels != blank else { throw OperationError(code: .verificationFailed) }
        return Readback(hasInfo: info != nil, hasAuthoredInfo: infoMatches,
            media: page.getBoxRect(.mediaBox), crop: page.getBoxRect(.cropBox), rotation: page.rotationAngle,
            selection: selection.bounds(for: native), pixels: pixels)
    }
}

extension PlatformQualificationTests {
    func testT079AuthoredIDsPublishThroughSignedWorker() async throws {
        let ids = [Data(repeating: 0xa1, count: 16), Data(repeating: 0xb2, count: 16)]
        let bytes = T079StructuralTrial.source(ids: ids)
        let root = try physicalTestTemporaryDirectory()
            .appendingPathComponent("T079-authored-id-hosted-" + UUID().uuidString, isDirectory: true)
        let files = FileManager.default
        try files.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var canRemove = true
        defer { if canRemove { try? files.removeItem(at: root) } }
        let source = root.appendingPathComponent("source.pdf")
        let output = root.appendingPathComponent("sanitized.pdf")
        let workspace = root.appendingPathComponent("private", isDirectory: true)
        try bytes.write(to: source, options: .withoutOverwriting)
        let reader = try ReaderDocumentService(store: SessionStore(rootURL: workspace),
            workspaceURL: workspace, client: DocumentWorkerClient())
        canRemove = false
        do {
            let session = try await reader.open(.init(id: UUID(), selectedURL: source, role: .sourceRead))
            let revision = try XCTUnwrap(session.currentRevisionID)
            let operation = OperationRequest(operationID: UUID(), sessionID: session.sessionID, expectedRevisionID: revision,
                command: .sanitize(.init(revisionID: revision, classes: [.metadata],
                    consent: .init(revisionID: revision, classes: [.metadata], acknowledgesIrreversibility: true))),
                idempotencyKey: UUID())
            let result = try await reader.sanitizeAndSaveCopy(operation,
                destination: .init(id: UUID(), selectedURL: output, role: .outputWrite))
            let published = try Data(contentsOf: output)
            try MetadataSanitizationReadback.compare(source: bytes, candidate: published)
            let inventory = try T079StructuralTrial.inventory(published)
            XCTAssertEqual(inventory.id, .array(ids.map { .string($0) }))
            XCTAssertTrue(inventory.hasCleanRetainedGraph)
            XCTAssertEqual(result.receipt.outputSHA256, E2PlatformPDF.hash(published))
            XCTAssertEqual(result.scope.operationID, operation.operationID)
            XCTAssertEqual(try Data(contentsOf: source), bytes)
            let current = try await reader.snapshot(session: session.sessionID)
            XCTAssertEqual(current, session)
        } catch {
            do {
                try await reader.finish()
                canRemove = true
            } catch {
                XCTFail("Authored ID fixture teardown failed: \(error)")
            }
            throw error
        }
        try await reader.finish()
        canRemove = true
    }

    func testT079ProductionReadbackAcceptsBothQualifiedWriterOutputs() async throws {
        let ids = [Data(repeating: 0xa1, count: 16), Data(repeating: 0xb2, count: 16)]
        let cases: [[Data]?] = [nil, ids]
        for originalIDs in cases {
            let source = T079StructuralTrial.source(ids: originalIDs)
            let evidence = try await runT079CorrectiveWriter(source)
            let plist = try PropertyListSerialization.propertyList(from: evidence, options: [], format: nil)
            let candidate = try XCTUnwrap((plist as? [String: Any])?["candidate"] as? Data)
            XCTAssertNoThrow(try MetadataSanitizationReadback.compare(source: source, candidate: candidate))
        }
    }

    func testT079ProductionReadbackRejectsResidueIDDriftHistoryAndRetainedChanges() throws {
        let ids = [Data(repeating: 0xa1, count: 16), Data(repeating: 0xb2, count: 16)]
        let source = T079StructuralTrial.source(ids: ids)
        let candidate = T079StructuralTrial.source(ids: ids, info: .absent)
        XCTAssertNoThrow(try MetadataSanitizationReadback.compare(source: source, candidate: candidate))
        XCTAssertNoThrow(try MetadataSanitizationReadback.compare(
            source: T079StructuralTrial.source(ids: nil), candidate: T079StructuralTrial.source(ids: nil, info: .absent)))
        var changedSecond = ids[1]
        changedSecond[0] ^= 1
        var streamChange = candidate
        let color = try XCTUnwrap(streamChange.range(of: Data("0.2 0.4 0.8 rg".utf8)))
        streamChange[color.lowerBound + 2] = 0x33
        let replacedKey = try XCTUnwrap(candidate.range(of: Data("/CropBox".utf8)))
        var unknownCarrier = candidate
        unknownCarrier.replaceSubrange(replacedKey, with: Data("/Unknown".utf8))
        let residue = [
            T079StructuralTrial.source(ids: ids),
            T079StructuralTrial.source(ids: ids, info: .orphan),
            T079StructuralTrial.source(ids: ids, info: .absent, extraUnreferencedObject: true),
            T079StructuralTrial.source(ids: Array(ids.reversed()), info: .absent),
            T079StructuralTrial.source(ids: [ids[0], changedSecond], info: .absent),
            T079StructuralTrial.source(ids: nil, info: .absent),
            candidate + source,
            streamChange,
            unknownCarrier
        ]
        for (index, output) in residue.enumerated() {
            XCTAssertThrowsError(try MetadataSanitizationReadback.compare(source: source, candidate: output),
                                 "T079 tamper control \(index) was admitted.")
        }
    }
}
#endif
