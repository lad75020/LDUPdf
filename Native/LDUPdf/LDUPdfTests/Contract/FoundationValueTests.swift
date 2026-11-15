import Foundation
import Testing
@testable import LDUPdf

/// Source-only RED specification. No execution result is claimed by this file.
@Suite("T009 remaining foundation values")
nonisolated struct FoundationValueTests {
    @Test func rawCarriersRoundTripAndMeetValueBoundaryRequirements() throws {
        try fvRoundTrip(T009FoundationFixture.session())
        try fvRoundTrip(T009FoundationFixture.revision())
        try fvRoundTrip(T009FoundationFixture.grant())
        try fvRoundTrip(T009FoundationFixture.delta())
        try fvRoundTrip(T009FoundationFixture.capability())
        try fvRoundTrip(T009FoundationFixture.transaction())
        try fvRoundTrip(T009FoundationFixture.recovery())
        try fvRoundTrip(T009FoundationFixture.identity)
        try fvRoundTrip(T009FoundationFixture.stage)
        try fvRoundTrip(T009FoundationFixture.consent())
        try fvRoundTrip(T009FoundationFixture.report())
        try fvRoundTrip(T009FoundationFixture.output)
        try fvRoundTrip(T009FoundationFixture.evidence())
        try fvRoundTrip(FileGrantExpiryPolicy.until(T009FoundationFixture.later))
        fvRequireValue(PrivateRelativePath.self)
        fvRequireValue(PreservationReport.self)
        fvRequireValue(RevisionBinding.self)
        fvRequireValue(OutputDestinationIdentity.self)
        fvRequireValue(RecoveryArtifactReference.self)
    }

    @Test func independentV1RevisionFixtureAdmitsExactImmutableMetadata() throws {
        let revision = try fvDecoder().decode(DocumentRevision.self, from: Data(T009FoundationFixture.revisionJSON.utf8))
        #expect(revision == T009FoundationFixture.revision())
        #expect(DocumentRevision.currentSchemaVersion == 1)
        #expect(DocumentSession.currentSchemaVersion == 1)
        #expect(FileGrant.currentSchemaVersion == 1)
        #expect(EditDelta.currentSchemaVersion == 1)
        #expect(Capability.currentSchemaVersion == 1)
        #expect(OutputTransaction.currentSchemaVersion == 1)
        #expect(RecoveryRecord.currentSchemaVersion == 1)
        try revision.validate()
        let child = T009FoundationFixture.revision(id: T009FoundationFixture.r1, parent: revision.revisionID)
        try child.validate()
        #expect(revision.parentRevisionID == nil)
        #expect(revision.pageManifest.pageIDs == [T009FoundationFixture.a, T009FoundationFixture.b])
        #expect(child.parentRevisionID == revision.revisionID)
    }

    @Test func privatePathsAreConfinedLexicallyWithoutResolvingSymlinks() throws {
        for path in ["revisions/a.pdf", "stage/opaque-name.pdf", "a.pdf"] {
            try PrivateRelativePath(rawValue: path).validate()
        }
        // No disk access: even a path through a hypothetical symlink is only a lexical value.
        try PrivateRelativePath(rawValue: "possible-link/child.pdf").validate()
        for path in ["", "/private/a.pdf", "../a.pdf", "a/../b.pdf", "./a.pdf", "a/./b.pdf",
                     "a//b.pdf", "a/", "a\\b.pdf", "C:\\a.pdf", "C:/a.pdf", "a\u{0000}.pdf", "file:///private/a.pdf"] {
            #expect(throws: OperationError(code: .unsupportedContent)) {
                try PrivateRelativePath(rawValue: path).validate()
            }
            try fvExpectDecodeError(T009FoundationFixture.revision(path: path), code: .unsupportedContent)
        }
    }

    @Test func revisionAdmissionChecksHashBytesPagesAndParentWithoutOverflow() throws {
        for hash in ["", " ", String(repeating: "g", count: 64), String(repeating: "a", count: 63)] {
            let revision = T009FoundationFixture.revision(hash: hash)
            #expect(throws: OperationError(code: .unsupportedContent)) { try revision.validate() }
            try fvExpectDecodeError(revision, code: .unsupportedContent)
        }
        for count in [Int64(0), -1, .min] {
            let revision = T009FoundationFixture.revision(bytes: count)
            #expect(throws: OperationError(code: .unsupportedContent)) { try revision.validate() }
        }
        // Metadata validation must not increment/multiply a positive Int64 into overflow.
        try T009FoundationFixture.revision(bytes: .max).validate()
        for revision in [
            T009FoundationFixture.revision(pages: []),
            T009FoundationFixture.revision(pages: [T009FoundationFixture.a, T009FoundationFixture.a]),
            T009FoundationFixture.revision(parent: T009FoundationFixture.r0)
        ] {
            #expect(throws: OperationError(code: .unsupportedContent)) { try revision.validate() }
            try fvExpectDecodeError(revision, code: .unsupportedContent)
        }
    }

    @Test func sessionDirtyTracksExactCurrentAndSavedRevisionWithoutSourceAutosave() throws {
        let imported = T009FoundationFixture.revision()
        let edited = T009FoundationFixture.revision(id: T009FoundationFixture.r1, parent: imported.revisionID,
                                                   hash: T009FoundationFixture.hashB)
        let further = T009FoundationFixture.revision(id: T009FoundationFixture.r2, parent: edited.revisionID)
        let catalog = [imported, edited, further]
        for session in [
            T009FoundationFixture.session(),
            T009FoundationFixture.session(current: edited.revisionID, revisions: catalog, dirty: true),
            T009FoundationFixture.session(current: edited.revisionID, saved: edited.revisionID, revisions: catalog),
            T009FoundationFixture.session(current: further.revisionID, saved: edited.revisionID, revisions: catalog, dirty: true)
        ] { try session.validate() }
        #expect(imported.contentHash == T009FoundationFixture.hashA)
        #expect(imported.privateRelativePath.rawValue == "revisions/base.pdf")
        #expect(T009FoundationFixture.session().savedOutputRevisionID == nil)
        let invalid = T009FoundationFixture.session(current: edited.revisionID, revisions: catalog, dirty: false)
        #expect(throws: OperationError(code: .unsupportedContent)) { try invalid.validate() }
        try fvExpectDecodeError(invalid, code: .unsupportedContent)
    }

    @Test func sessionRejectsDuplicateOrDanglingRevisionsAndNonexactPageOrder() throws {
        let base = T009FoundationFixture.revision()
        let missing = T009FoundationFixture.r2
        let invalid = [
            T009FoundationFixture.session(revisions: [base, base]),
            T009FoundationFixture.session(imported: missing),
            T009FoundationFixture.session(current: missing),
            T009FoundationFixture.session(saved: missing),
            T009FoundationFixture.session(revisions: [base, T009FoundationFixture.revision(id: T009FoundationFixture.r1, parent: missing)]),
            T009FoundationFixture.session(pages: [T009FoundationFixture.b, T009FoundationFixture.a]),
            T009FoundationFixture.session(pages: [T009FoundationFixture.a, T009FoundationFixture.a]),
            T009FoundationFixture.session(pages: [T009FoundationFixture.foreign])
        ]
        for value in invalid {
            #expect(throws: OperationError(code: .unsupportedContent)) { try value.validate() }
            try fvExpectDecodeError(value, code: .unsupportedContent)
        }
        let cycle = [T009FoundationFixture.revision(parent: T009FoundationFixture.r1),
                     T009FoundationFixture.revision(id: T009FoundationFixture.r1, parent: T009FoundationFixture.r0)]
        #expect(throws: OperationError(code: .unsupportedContent)) {
            try T009FoundationFixture.session(revisions: cycle).validate()
        }
    }

    @Test func sourceSessionCannotAdoptAnUnrelatedRevisionRoot() throws {
        let detached = T009FoundationFixture.revision(id: T009FoundationFixture.r1,
            hash: T009FoundationFixture.hashB, pages: [T009FoundationFixture.foreign])
        let session = T009FoundationFixture.session(current: detached.revisionID,
            revisions: [T009FoundationFixture.revision(), detached],
            pages: detached.pageManifest.pageIDs, dirty: true)
        #expect(throws: OperationError(code: .unsupportedContent)) { try session.validate() }
        try fvExpectDecodeError(session, code: .unsupportedContent)
    }

    @Test func newBlankCannotAdoptMultipleRevisionRoots() throws {
        let detached = T009FoundationFixture.revision(id: T009FoundationFixture.r1,
            hash: T009FoundationFixture.hashB)
        let session = T009FoundationFixture.session(source: .newBlank, sourceGrant: nil, identity: nil,
            imported: nil, current: detached.revisionID,
            revisions: [T009FoundationFixture.revision(), detached], dirty: true)
        #expect(throws: OperationError(code: .unsupportedContent)) { try session.validate() }
        try fvExpectDecodeError(session, code: .unsupportedContent)
    }

    @Test func explicitNewBlankIsDistinctFromAnEmptyOrUnboundImport() throws {
        let blank = T009FoundationFixture.session(source: .newBlank, sourceGrant: nil, identity: nil,
                                                 imported: nil, current: nil, revisions: [], pages: [], dirty: true)
        try blank.validate()
        try fvRoundTrip(blank)
        for value in [
            T009FoundationFixture.session(source: .source, sourceGrant: nil, identity: nil,
                                         imported: nil, current: nil, revisions: [], pages: [], dirty: true),
            T009FoundationFixture.session(source: .newBlank, imported: nil),
            T009FoundationFixture.session(source: .newBlank, sourceGrant: nil, identity: nil,
                                         imported: nil, current: nil, revisions: [], pages: []),
            T009FoundationFixture.session(sourceGrant: nil),
            T009FoundationFixture.session(identity: nil)
        ] {
            #expect(throws: OperationError(code: .unsupportedContent)) { try value.validate() }
            try fvExpectDecodeError(value, code: .unsupportedContent)
        }
    }

    @Test func sourceHashLockPermissionsAndCommittedVerificationMustAgree() throws {
        let changedIdentity = SourceIdentity(resourceIdentifier: Data([1]), contentHash: T009FoundationFixture.hashB)
        for value in [
            T009FoundationFixture.session(identity: changedIdentity),
            T009FoundationFixture.session(identity: SourceIdentity(resourceIdentifier: Data(), contentHash: T009FoundationFixture.hashA)),
            T009FoundationFixture.session(locked: true, permissionLocked: false),
            T009FoundationFixture.session(locked: false, permissionLocked: true)
        ] {
            #expect(throws: OperationError(code: .unsupportedContent)) { try value.validate() }
        }
        try T009FoundationFixture.session(locked: true, permissionLocked: true).validate()
        for state in [VerificationState.pending, .failed] {
            let session = T009FoundationFixture.session(revisions: [T009FoundationFixture.revision(verification: state)])
            #expect(throws: OperationError(code: .verificationFailed)) { try session.validate() }
            try fvExpectDecodeError(session, code: .verificationFailed)
        }
    }

    @Test func grantsCheckOpaqueIdentityStalenessExpiryAndNonnegativeAcquisitionCount() throws {
        try T009FoundationFixture.grant().validate()
        for count in [0, 1, Int.max] {
            try T009FoundationFixture.grant(count: count).validate(at: T009FoundationFixture.now)
        }
        #expect(throws: OperationError(code: .unsupportedContent)) {
            try T009FoundationFixture.grant(count: -1).validate(at: T009FoundationFixture.now)
        }
        #expect(throws: OperationError(code: .unsupportedContent)) {
            try T009FoundationFixture.grant(identity: Data()).validate(at: T009FoundationFixture.now)
        }
        #expect(throws: OperationError(code: .accessRevoked)) {
            try T009FoundationFixture.grant(stale: true).validate(at: T009FoundationFixture.now)
        }
        for expiry in [T009FoundationFixture.earlier, T009FoundationFixture.now] {
            #expect(throws: OperationError(code: .accessRevoked)) {
                try T009FoundationFixture.grant(expiry: .until(expiry)).validate(at: T009FoundationFixture.now)
            }
        }
        try T009FoundationFixture.grant(expiry: .until(T009FoundationFixture.later)).validate(at: T009FoundationFixture.now)
        try fvExpectDecodeError(T009FoundationFixture.grant(count: -1), code: .unsupportedContent)
    }

    @Test func editDeltaBindsExactBaseProducedRevisionAndUndo() throws {
        let original = T009FoundationFixture.session()
        let produced = T009FoundationFixture.revision(id: T009FoundationFixture.r1, parent: T009FoundationFixture.r0,
                                                     pages: [T009FoundationFixture.b, T009FoundationFixture.a])
        let delta = T009FoundationFixture.delta()
        try delta.validate()
        try delta.validate(in: original, producing: produced)
        #expect(original.currentRevisionID == T009FoundationFixture.r0)
        #expect(original.pageIDs == [T009FoundationFixture.a, T009FoundationFixture.b])
        let advanced = T009FoundationFixture.session(current: produced.revisionID,
            revisions: [T009FoundationFixture.revision(), produced], pages: produced.pageManifest.pageIDs, dirty: true)
        #expect(throws: OperationError(code: .revisionConflict)) { try delta.validate(in: advanced, producing: produced) }
        let wrongParent = T009FoundationFixture.revision(id: T009FoundationFixture.r1, parent: T009FoundationFixture.r2)
        #expect(throws: OperationError(code: .revisionConflict)) { try delta.validate(in: original, producing: wrongParent) }
    }

    @Test func editDeltaRejectsDuplicateReferencesAndContradictoryPreservation() throws {
        for value in [
            T009FoundationFixture.delta(new: T009FoundationFixture.r0),
            T009FoundationFixture.delta(undo: T009FoundationFixture.r2),
            T009FoundationFixture.delta(pages: [T009FoundationFixture.a, T009FoundationFixture.a]),
            T009FoundationFixture.delta(resources: [T009FoundationFixture.operation, T009FoundationFixture.operation]),
            T009FoundationFixture.delta(preservation: PreservationReport(preserved: [.forms], lost: [.forms])),
            T009FoundationFixture.delta(preservation: PreservationReport(preserved: [.text, .text], lost: [])),
            T009FoundationFixture.delta(preservation: PreservationReport(preserved: [], lost: [.forms]), warnings: [])
        ] {
            #expect(throws: OperationError(code: .unsupportedContent)) { try value.validate() }
            try fvExpectDecodeError(value, code: .unsupportedContent)
        }
        let produced = T009FoundationFixture.revision(id: T009FoundationFixture.r1, parent: T009FoundationFixture.r0)
        #expect(throws: OperationError(code: .revisionConflict)) {
            try T009FoundationFixture.delta(pages: [T009FoundationFixture.foreign])
                .validate(in: T009FoundationFixture.session(), producing: produced)
        }
        try T009FoundationFixture.delta(preservation: PreservationReport(preserved: [.text], lost: [.forms]),
                                         warnings: [.fidelityRequiresReview]).validate()
    }

    @Test func readyCapabilityRequiresAnExactlyBoundQualificationReference() throws {
        let ready = T009FoundationFixture.capability()
        try ready.validate()
        try ready.requireReady()
        try fvRoundTrip(ready)
        let unavailable = T009FoundationFixture.capability(qualification: .unqualified, status: .unavailable,
                                                         reason: .providerUnqualified, evidence: nil)
        try unavailable.validate()
        #expect(throws: OperationError(code: .providerUnqualified)) { try unavailable.requireReady() }
        let unsupported = T009FoundationFixture.capability(status: .unsupported, reason: .unsupportedContent)
        try unsupported.validate()
        #expect(throws: OperationError(code: .unsupportedContent)) { try unsupported.requireReady() }
    }

    @Test func unqualifiedUnavailableOrReviewCapabilityCannotAdvertiseReady() throws {
        // providerUnqualified is the real contract here, also used by the temporary stubs.
        // Positive ready admission in the preceding test prevents a false GREEN.
        for value in [
            T009FoundationFixture.capability(qualification: .unqualified),
            T009FoundationFixture.capability(qualification: .failed),
            T009FoundationFixture.capability(evidence: nil)
        ] {
            #expect(throws: OperationError(code: .providerUnqualified)) { try value.validate() }
            try fvExpectDecodeError(value, code: .providerUnqualified)
        }
        let review = T009FoundationFixture.capability(limitations: [.rasterizedContent])
        #expect(throws: OperationError(code: .fidelityRequiresReview)) { try review.validate() }
        #expect(throws: OperationError(code: .fidelityRequiresReview)) { try review.requireReady() }
        try fvExpectDecodeError(review, code: .fidelityRequiresReview)
        let unavailable = T009FoundationFixture.capability(status: .unavailable, reason: .providerUnavailable)
        #expect(throws: OperationError(code: .providerUnavailable)) { try unavailable.requireReady() }
    }

    @Test func capabilityEvidenceCannotBeReusedAcrossProviderVersionPlatformOrOperation() throws {
        let differentPlatform = CapabilityPlatform(operatingSystem: .macOS, majorVersion: 28, minorVersion: 0,
                                                   architecture: .arm64, channel: .release)
        for evidence in [
            T009FoundationFixture.evidence(provider: .pdfKit),
            T009FoundationFixture.evidence(version: ProviderVersion(major: 2, minor: 0, patch: 0)),
            T009FoundationFixture.evidence(platform: differentPlatform),
            T009FoundationFixture.evidence(operation: .publish)
        ] {
            let value = T009FoundationFixture.capability(evidence: evidence)
            #expect(throws: OperationError(code: .providerUnqualified)) { try value.validate() }
            try fvExpectDecodeError(value, code: .providerUnqualified)
        }
        let invalidVersion = T009FoundationFixture.capability(version: ProviderVersion(major: -1, minor: 0, patch: 0))
        #expect(throws: OperationError(code: .unsupportedContent)) { try invalidVersion.validate() }
    }

    @Test func newCopyFollowsEachLegalStateEdgeAndPreservesInputValue() throws {
        let states: [PublicationState] = [.planned, .staging, .validating, .readyToPublish, .publishing, .committed]
        for index in 0..<(states.count - 1) {
            let value = T009FoundationFixture.transaction(state: states[index], stage: T009FoundationFixture.stage,
                verification: T009FoundationFixture.report(), published: states[index] == .publishing ? T009FoundationFixture.output : nil)
            try value.validate()
            let next = try value.transition(to: states[index + 1])
            #expect(next.publicationState == states[index + 1])
            #expect(next.transactionID == value.transactionID)
            #expect(next.input == value.input)
            #expect(next.outputGrantID == value.outputGrantID)
            #expect(next.stage == value.stage)
            #expect(value.publicationState == states[index])
        }
        for state in [PublicationState.planned, .staging, .validating, .readyToPublish] {
            for terminal in [PublicationState.failed, .cancelled] {
                let value = T009FoundationFixture.transaction(state: state, stage: T009FoundationFixture.stage,
                                                              verification: T009FoundationFixture.report())
                #expect(try value.transition(to: terminal).publicationState == terminal)
            }
        }
    }

    @Test func publicationCannotSkipGoBackOrRestartATerminalTransaction() {
        for (from, to) in [(PublicationState.planned, PublicationState.publishing),
                           (.staging, .committed), (.validating, .staging), (.readyToPublish, .planned),
                           (.failed, .staging), (.cancelled, .planned)] {
            #expect(throws: OperationError(code: .unsupportedContent)) {
                try T009FoundationFixture.transaction(state: from).transition(to: to)
            }
        }
        for state in [PublicationState.committed, .recoveryRequired] {
            #expect(throws: OperationError(code: .recoveryRequired)) {
                try T009FoundationFixture.transaction(state: state).transition(to: .staging)
            }
        }
    }

    @Test func newCopyRefusesExistingDestinationsAndSourceAliasesFromIdentityReadback() throws {
        let base = T009FoundationFixture.transaction()
        try base.validate(inputRevision: T009FoundationFixture.revision(), outputGrant: T009FoundationFixture.grant(),
                          sourceIdentity: T009FoundationFixture.identity, observedDestination: T009FoundationFixture.destination)
        for existing in [T009FoundationFixture.identity,
                         SourceIdentity(resourceIdentifier: Data([9]), contentHash: T009FoundationFixture.hashB)] {
            // Symlink/hard-link aliases have the same opaque resource ID; no path-string comparison.
            let observed = OutputDestinationIdentity(selectedResourceIdentity: Data([2]), existingFileIdentity: existing)
            #expect(throws: OperationError(code: .nameCollision)) {
                try base.validate(inputRevision: T009FoundationFixture.revision(), outputGrant: T009FoundationFixture.grant(),
                                  sourceIdentity: T009FoundationFixture.identity, observedDestination: observed)
            }
        }
        let invalid = T009FoundationFixture.transaction(collision: .replaceConfirmed)
        #expect(throws: OperationError(code: .unsupportedContent)) { try invalid.validate() }
        try fvExpectDecodeError(invalid, code: .unsupportedContent)
    }

    @Test func replacementRequiresExactConsentBackupAndUnchangedDestination() throws {
        let destination = T009FoundationFixture.replaceDestination
        let consent = T009FoundationFixture.consent()
        let ready = T009FoundationFixture.transaction(state: .readyToPublish, intent: .confirmedReplace,
            destination: destination, consent: consent, stage: T009FoundationFixture.stage,
            verification: T009FoundationFixture.report(), backup: T009FoundationFixture.backup)
        try ready.validate(inputRevision: T009FoundationFixture.revision(), outputGrant: T009FoundationFixture.grant(),
                           sourceIdentity: T009FoundationFixture.identity, observedDestination: destination)
        #expect(try ready.transition(to: .publishing).publicationState == .publishing)
        for receipt in [Optional<ReplaceConsentReceipt>.none,
                        T009FoundationFixture.consent(transaction: T009FoundationFixture.otherOperation),
                        T009FoundationFixture.consent(input: RevisionBinding(revisionID: T009FoundationFixture.r1, contentHash: T009FoundationFixture.hashA)),
                        T009FoundationFixture.consent(input: RevisionBinding(revisionID: T009FoundationFixture.r0, contentHash: T009FoundationFixture.hashB)),
                        T009FoundationFixture.consent(grant: T009FoundationFixture.otherOperation),
                        T009FoundationFixture.consent(destination: T009FoundationFixture.destination)] {
            let invalid = T009FoundationFixture.transaction(intent: .confirmedReplace, destination: destination, consent: receipt)
            #expect(throws: OperationError(code: .permissionDenied)) { try invalid.validate() }
        }
        let missingBackup = T009FoundationFixture.transaction(state: .readyToPublish, intent: .confirmedReplace,
            destination: destination, consent: consent, stage: T009FoundationFixture.stage,
            verification: T009FoundationFixture.report())
        #expect(throws: OperationError(code: .verificationFailed)) { try missingBackup.transition(to: .publishing) }
        let wrongBackup = T009FoundationFixture.transaction(state: .readyToPublish, intent: .confirmedReplace,
            destination: destination, consent: consent, stage: T009FoundationFixture.stage,
            verification: T009FoundationFixture.report(), backup: T009FoundationFixture.stage)
        #expect(throws: OperationError(code: .verificationFailed)) { try wrongBackup.transition(to: .publishing) }
        let changed = OutputDestinationIdentity(selectedResourceIdentity: Data([2]), existingFileIdentity:
            SourceIdentity(resourceIdentifier: Data([1]), contentHash: T009FoundationFixture.hashB))
        #expect(throws: OperationError(code: .sourceChanged)) {
            try ready.validate(inputRevision: T009FoundationFixture.revision(), outputGrant: T009FoundationFixture.grant(),
                               sourceIdentity: T009FoundationFixture.identity, observedDestination: changed)
        }
    }

    @Test func publishPreflightBindsRevisionGrantAndVerifiedStage() throws {
        for report in [Optional<OutputVerificationReport>.none, T009FoundationFixture.report(state: .pending),
                       T009FoundationFixture.report(state: .failed), T009FoundationFixture.report(hash: T009FoundationFixture.hashA),
                       T009FoundationFixture.report(artifact: T009FoundationFixture.otherOperation)] {
            let value = T009FoundationFixture.transaction(state: .readyToPublish, stage: T009FoundationFixture.stage, verification: report)
            #expect(throws: OperationError(code: .verificationFailed)) { try value.validate() }
            try fvExpectDecodeError(value, code: .verificationFailed)
        }
        let noStage = T009FoundationFixture.transaction(state: .readyToPublish, verification: T009FoundationFixture.report())
        #expect(throws: OperationError(code: .verificationFailed)) { try noStage.transition(to: .publishing) }
        let value = T009FoundationFixture.transaction()
        #expect(throws: OperationError(code: .revisionConflict)) {
            try value.validate(inputRevision: T009FoundationFixture.revision(id: T009FoundationFixture.r1),
                outputGrant: T009FoundationFixture.grant(), sourceIdentity: T009FoundationFixture.identity,
                observedDestination: T009FoundationFixture.destination)
        }
        #expect(throws: OperationError(code: .revisionConflict)) {
            try value.validate(inputRevision: T009FoundationFixture.revision(hash: T009FoundationFixture.hashB),
                outputGrant: T009FoundationFixture.grant(), sourceIdentity: T009FoundationFixture.identity,
                observedDestination: T009FoundationFixture.destination)
        }
        #expect(throws: OperationError(code: .permissionDenied)) {
            try value.validate(inputRevision: T009FoundationFixture.revision(), outputGrant: T009FoundationFixture.grant(role: .sourceRead),
                sourceIdentity: T009FoundationFixture.identity, observedDestination: T009FoundationFixture.destination)
        }
        #expect(throws: OperationError(code: .accessRevoked)) {
            try value.validate(inputRevision: T009FoundationFixture.revision(), outputGrant: T009FoundationFixture.grant(stale: true),
                sourceIdentity: T009FoundationFixture.identity, observedDestination: T009FoundationFixture.destination)
        }
        #expect(throws: OperationError(code: .permissionDenied)) {
            try value.validate(inputRevision: T009FoundationFixture.revision(),
                outputGrant: T009FoundationFixture.grant(id: T009FoundationFixture.otherOperation),
                sourceIdentity: T009FoundationFixture.identity, observedDestination: T009FoundationFixture.destination)
        }
    }

    @Test func interruptedPublicationNeedsRecoveryAndCommitRequiresBoundReadback() throws {
        let publishing = T009FoundationFixture.transaction(state: .publishing, stage: T009FoundationFixture.stage,
                                                          verification: T009FoundationFixture.report())
        for target in [PublicationState.failed, .cancelled, .staging, .committed] {
            #expect(throws: OperationError(code: .recoveryRequired)) { try publishing.transition(to: target) }
        }
        #expect(try publishing.transition(to: .recoveryRequired).publicationState == .recoveryRequired)
        let wrongOutput = PublishedOutputReference(outputID: T009FoundationFixture.operation,
            selectedResourceIdentity: Data([8]), contentHash: T009FoundationFixture.hashA)
        #expect(throws: OperationError(code: .recoveryRequired)) {
            try T009FoundationFixture.transaction(state: .publishing, stage: T009FoundationFixture.stage,
                verification: T009FoundationFixture.report(), published: wrongOutput).transition(to: .committed)
        }
        for phase in [PublicationState.publishing, .recoveryRequired, .committed] {
            let journal = T009FoundationFixture.recovery(phase: phase)
            try journal.validate()
            #expect(throws: OperationError(code: .recoveryRequired)) { try journal.requireUnambiguousOutcome() }
        }
        let committed = T009FoundationFixture.recovery(phase: .committed, output: T009FoundationFixture.output)
        try committed.validate()
        try committed.requireUnambiguousOutcome()
        try T009FoundationFixture.transaction(state: .committed, stage: T009FoundationFixture.stage,
            verification: T009FoundationFixture.report(), published: T009FoundationFixture.output).validate()
    }

    @Test func nonPublishingOutcomesCannotCarryCommittedOutput() throws {
        for phase in [PublicationState.planned, .staging, .validating, .readyToPublish, .failed, .cancelled] {
            let record = T009FoundationFixture.recovery(phase: phase, output: T009FoundationFixture.output)
            #expect(throws: OperationError(code: .recoveryRequired)) { try record.validate() }
            #expect(throws: OperationError(code: .recoveryRequired)) { try record.requireUnambiguousOutcome() }
            try fvExpectDecodeError(record, code: .recoveryRequired)
            let transaction = T009FoundationFixture.transaction(state: phase, stage: T009FoundationFixture.stage,
                verification: T009FoundationFixture.report(), published: T009FoundationFixture.output)
            #expect(throws: OperationError(code: .recoveryRequired)) { try transaction.validate() }
            try fvExpectDecodeError(transaction, code: .recoveryRequired)
        }
    }

    @Test func foundationRequestRetainsMultipleBindingsConsentAndOutputIntent() throws {
        let extra = OperationSourceBinding(sessionID: SessionID(rawValue: UUID()), revisionID: RevisionID(rawValue: UUID()))
        let consent = T009FoundationFixture.consent()
        let output = T009FoundationFixture.transaction(intent: .confirmedReplace,
            destination: T009FoundationFixture.replaceDestination, consent: consent)
        let request = OperationRequest(operationID: UUID(), sessionID: T009FoundationFixture.sessionID,
            expectedRevisionID: T009FoundationFixture.r0,
            command: .extractPages(range: OrderedPageRange(pageIDs: [T009FoundationFixture.a])),
            idempotencyKey: UUID(), additionalSources: [extra], consentReceipt: consent, outputIntent: output)
        try request.validate()
        try fvRoundTrip(request)
        #expect(request.additionalSources == [extra])
        let object = try fvObject(fvEncoder().encode(request))
        #expect(object["additionalSources"] != nil)
        #expect(object["consentReceipt"] != nil)
        #expect(object["outputIntent"] != nil)
    }

    @Test func foundationRequestRejectsDuplicateSourcesAndMismatchedOutputBindings() throws {
        let primary = OperationSourceBinding(sessionID: T009FoundationFixture.sessionID, revisionID: T009FoundationFixture.r0)
        let extra = OperationSourceBinding(sessionID: SessionID(rawValue: UUID()), revisionID: RevisionID(rawValue: UUID()))
        for sources in [[primary], [extra, extra]] {
            let request = OperationRequest(operationID: UUID(), sessionID: primary.sessionID,
                expectedRevisionID: primary.revisionID,
                command: .extractPages(range: OrderedPageRange(pageIDs: [T009FoundationFixture.a])),
                idempotencyKey: UUID(), additionalSources: sources)
            #expect(throws: OperationError(code: .revisionConflict)) { try request.validate() }
            try fvExpectDecodeError(request, code: .revisionConflict)
        }
        let wrongRevision = OperationRequest(operationID: UUID(), sessionID: primary.sessionID,
            expectedRevisionID: T009FoundationFixture.r1,
            command: .extractPages(range: OrderedPageRange(pageIDs: [T009FoundationFixture.a])),
            idempotencyKey: UUID(), outputIntent: T009FoundationFixture.transaction())
        #expect(throws: OperationError(code: .revisionConflict)) { try wrongRevision.validate() }
        try fvExpectDecodeError(wrongRevision, code: .revisionConflict)
        let consent = T009FoundationFixture.consent()
        let output = T009FoundationFixture.transaction(intent: .confirmedReplace,
            destination: T009FoundationFixture.replaceDestination, consent: consent)
        let wrongConsent = OperationRequest(operationID: UUID(), sessionID: primary.sessionID,
            expectedRevisionID: primary.revisionID,
            command: .extractPages(range: OrderedPageRange(pageIDs: [T009FoundationFixture.a])),
            idempotencyKey: UUID(), consentReceipt: T009FoundationFixture.consent(transaction: UUID()), outputIntent: output)
        #expect(throws: OperationError(code: .permissionDenied)) { try wrongConsent.validate() }
        try fvExpectDecodeError(wrongConsent, code: .permissionDenied)
    }

    @Test func recoveryArtifactsAreUniqueSafePrivateReferencesWithoutContentPayloads() throws {
        let valid = T009FoundationFixture.recovery()
        try valid.validate()
        for artifacts in [
            [valid.artifacts[0], valid.artifacts[0]],
            [valid.artifacts[0], RecoveryArtifactReference(role: .backup,
                artifact: T009FoundationFixture.artifact(id: T009FoundationFixture.otherOperation))],
            [RecoveryArtifactReference(role: .stage, artifact: T009FoundationFixture.artifact(path: "../escaped.pdf"))],
            [RecoveryArtifactReference(role: .backup, artifact: T009FoundationFixture.artifact(bytes: 0))],
            [RecoveryArtifactReference(role: .verificationEvidence, artifact: T009FoundationFixture.artifact(hash: ""))]
        ] {
            let value = T009FoundationFixture.recovery(artifacts: artifacts)
            #expect(throws: OperationError(code: .unsupportedContent)) { try value.validate() }
            try fvExpectDecodeError(value, code: .unsupportedContent)
        }
    }

    @Test func allSevenEnvelopesRejectUnknownSchemasWithoutInventingMigration() throws {
        for wire in try fvWires() {
            for version in [0, -1, 2, Int.max] {
                var object = try fvObject(wire.data)
                object["schemaVersion"] = version
                #expect(throws: OperationError(code: .unsupportedFormat)) { try wire.decode(fvData(object)) }
            }
        }
    }

    @Test func requiredFieldsCannotBeMissingOrNullInAnyEnvelope() throws {
        for wire in try fvWires() {
            for key in wire.requiredKeys {
                var missing = try fvObject(wire.data)
                missing.removeValue(forKey: key)
                #expect(throws: DecodingError.self) { try wire.decode(fvData(missing)) }
                var null = try fvObject(wire.data)
                null[key] = NSNull()
                #expect(throws: DecodingError.self) { try wire.decode(fvData(null)) }
            }
        }
    }

    @Test func fieldTypesCannotBeCoercedOrNestedRequiredFieldsOmitted() throws {
        for wire in try fvWires() {
            let versions: [Any] = ["1", 1.5, true, [] as [String]]
            for version in versions {
                var object = try fvObject(wire.data)
                object["schemaVersion"] = version
                #expect(throws: DecodingError.self) { try wire.decode(fvData(object)) }
            }
        }
        let revisions: [(String, Any)] = [("byteCount", "512"), ("byteCount", 1.5), ("byteCount", true),
            ("revisionID", ["rawValue": "bad-uuid"]), ("createdAt", "not-a-date"),
            ("pageManifest", [:] as [String: String]), ("privateRelativePath", NSNull())]
        for (key, value) in revisions {
            var object = try fvObject(fvEncoder().encode(T009FoundationFixture.revision()))
            object[key] = value
            #expect(throws: DecodingError.self) { try fvDecoder().decode(DocumentRevision.self, from: fvData(object)) }
        }
    }

    @Test func unknownEnumValuesAndAssociatedValueTagsFailClosed() throws {
        let mutations = [(0, "sourceState"), (1, "verificationState"), (2, "role"),
                         (4, "qualificationState"), (4, "status"), (4, "format"), (4, "provider"),
                         (5, "intent"), (5, "collisionPolicy"), (5, "publicationState"), (6, "phase")]
        let wires = try fvWires()
        for (index, key) in mutations {
            var object = try fvObject(wires[index].data)
            object[key] = "futureValue"
            #expect(throws: DecodingError.self) { try wires[index].decode(fvData(object)) }
        }
        var grant = try fvObject(wires[2].data)
        grant["expiryPolicy"] = ["foreverWithoutConsent": [:] as [String: String]]
        #expect(throws: DecodingError.self) { try wires[2].decode(fvData(grant)) }
        var delta = try fvObject(wires[3].data)
        delta["warnings"] = ["free diagnostic from a future producer"]
        #expect(throws: DecodingError.self) { try wires[3].decode(fvData(delta)) }
    }

    @Test func decodingRunsSemanticAdmissionIncludingNestedVersionChecks() throws {
        try fvExpectDecodeError(T009FoundationFixture.session(dirty: true), code: .unsupportedContent)
        try fvExpectDecodeError(T009FoundationFixture.revision(bytes: 0), code: .unsupportedContent)
        try fvExpectDecodeError(T009FoundationFixture.grant(identity: Data()), code: .unsupportedContent)
        try fvExpectDecodeError(T009FoundationFixture.delta(new: T009FoundationFixture.r0), code: .unsupportedContent)
        try fvExpectDecodeError(T009FoundationFixture.capability(qualification: .unqualified), code: .providerUnqualified)
        try fvExpectDecodeError(T009FoundationFixture.transaction(collision: .replaceConfirmed), code: .unsupportedContent)
        try fvExpectDecodeError(T009FoundationFixture.recovery(artifacts: [
            RecoveryArtifactReference(role: .stage, artifact: T009FoundationFixture.artifact(path: "/tmp/raw.pdf"))
        ]), code: .unsupportedContent)
        let futureRevision = T009FoundationFixture.revision(schema: 2)
        try fvExpectDecodeError(T009FoundationFixture.session(revisions: [futureRevision]), code: .unsupportedFormat)
    }

    @Test func persistenceHasExactValueFieldsOpaqueBookmarksAndNoSecretDiagnosticSlots() throws {
        for wire in try fvWires() {
            #expect(Set(try fvObject(wire.data).keys) == wire.encodedKeys)
            for key in ["resolvedURL", "sourceURL", "password", "documentText", "diagnostics", "futureField"] {
                var object = try fvObject(wire.data)
                object[key] = "SYNTHETIC_PRIVATE_CANARY"
                #expect(throws: DecodingError.self) { try wire.decode(fvData(object)) }
            }
        }
        let grant = try fvObject(fvEncoder().encode(T009FoundationFixture.grant()))
        #expect(grant["bookmarkData"] as? String == T009FoundationFixture.bookmark.base64EncodedString())
        var session = try fvObject(fvEncoder().encode(T009FoundationFixture.session()))
        var identity = try #require(session["sourceIdentity"] as? [String: Any])
        identity["resolvedURL"] = "file:///SYNTHETIC_PRIVATE_CANARY"
        session["sourceIdentity"] = identity
        #expect(throws: DecodingError.self) { try fvDecoder().decode(DocumentSession.self, from: fvData(session)) }
        var transaction = try fvObject(fvEncoder().encode(T009FoundationFixture.transaction()))
        var destination = try #require(transaction["destination"] as? [String: Any])
        destination["password"] = "SYNTHETIC_PRIVATE_CANARY"
        transaction["destination"] = destination
        #expect(throws: DecodingError.self) { try fvDecoder().decode(OutputTransaction.self, from: fvData(transaction)) }
        let delta = try fvObject(fvEncoder().encode(T009FoundationFixture.delta()))
        let preservation = try #require(delta["preservationReport"] as? [String: Any])
        #expect(Set(preservation.keys) == ["preserved", "lost"])
        let recovery = try fvObject(fvEncoder().encode(T009FoundationFixture.recovery()))
        let artifacts = try #require(recovery["artifacts"] as? [[String: Any]])
        for reference in artifacts {
            #expect(Set(reference.keys) == ["role", "artifact"])
            let artifact = try #require(reference["artifact"] as? [String: Any])
            #expect(Set(artifact.keys) == ["artifactID", "privateRelativePath", "contentHash", "byteCount"])
        }
    }

    @Test func malformedJSONAndOutOfRangeCountsFailWithoutTrapsOrSuccessFallback() throws {
        for wire in try fvWires() {
            for json in ["{", "null", "[]", #"{"schemaVersion":1,"schemaVersion":2}"#] {
                #expect(throws: (any Error).self) { try wire.decode(Data(json.utf8)) }
            }
        }
        let overflow = T009FoundationFixture.revisionJSON.replacingOccurrences(of: "\"byteCount\": 512",
                                                                               with: "\"byteCount\": 9223372036854775808")
        #expect(throws: DecodingError.self) { try fvDecoder().decode(DocumentRevision.self, from: Data(overflow.utf8)) }
        var grant = try fvObject(fvEncoder().encode(T009FoundationFixture.grant()))
        grant["acquisitionCount"] = "18446744073709551616"
        #expect(throws: DecodingError.self) { try fvDecoder().decode(FileGrant.self, from: fvData(grant)) }
    }

    private func fvRequireValue<Value: Codable & Sendable>(_ type: Value.Type) {}

    private func fvRoundTrip<Value: Codable & Sendable & Equatable>(_ value: Value) throws {
        let data = try fvEncoder().encode(value)
        #expect(try fvDecoder().decode(Value.self, from: data) == value)
    }

    private func fvExpectDecodeError<Value: Codable>(_ value: Value, code: OperationErrorCode) throws {
        let data = try fvEncoder().encode(value)
        #expect(throws: OperationError(code: code)) { try fvDecoder().decode(Value.self, from: data) }
    }

    private func fvEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private func fvDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private func fvObject(_ data: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func fvData(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    private func fvWire<Value: Codable & Sendable>(
        _ value: Value, required: Set<String>, optionalPresent: Set<String> = []
    ) throws -> T009FoundationWireCase {
        T009FoundationWireCase(data: try fvEncoder().encode(value), requiredKeys: required,
            encodedKeys: required.union(optionalPresent), decode: { data in
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                _ = try decoder.decode(Value.self, from: data)
            })
    }

    private func fvWires() throws -> [T009FoundationWireCase] {
        try [
            fvWire(T009FoundationFixture.session(), required: ["schemaVersion", "sessionID", "sourceState", "revisions", "pageIDs",
                "titleForUI", "dirty", "lockState", "permissionSnapshot", "recoveryState"],
                optionalPresent: ["sourceGrantID", "sourceIdentity", "importedRevisionID", "currentRevisionID"]),
            fvWire(T009FoundationFixture.revision(), required: ["schemaVersion", "revisionID", "contentHash", "privateRelativePath",
                "byteCount", "pageManifest", "createdAt", "triggeringOperationID", "verificationState"]),
            fvWire(T009FoundationFixture.grant(), required: ["schemaVersion", "grantID", "role", "selectedResourceIdentity", "stale",
                "acquisitionCount", "expiryPolicy"], optionalPresent: ["bookmarkData", "lastResolvedAt"]),
            fvWire(T009FoundationFixture.delta(), required: ["schemaVersion", "baseRevisionID", "newRevisionID", "affectedPageIDs",
                "affectedResourceIDs", "undoRevisionID", "preservationReport", "warnings"]),
            fvWire(T009FoundationFixture.capability(), required: ["schemaVersion", "operation", "format", "platform", "provider",
                "providerVersion", "qualificationState", "status", "fidelityLimitations"], optionalPresent: ["certificationEvidence"]),
            fvWire(T009FoundationFixture.transaction(), required: ["schemaVersion", "transactionID", "input", "outputGrantID", "intent",
                "destination", "collisionPolicy", "expectedFormat", "publicationState"]),
            fvWire(T009FoundationFixture.recovery(), required: ["schemaVersion", "transactionID", "revisionID", "phase", "artifacts"])
        ]
    }
}

private nonisolated struct T009FoundationWireCase: Sendable {
    let data: Data
    let requiredKeys: Set<String>
    let encodedKeys: Set<String>
    let decode: @Sendable (Data) throws -> Void
}

private nonisolated enum T009FoundationFixture {
    static let sessionID = SessionID(rawValue: id(1))
    static let r0 = RevisionID(rawValue: id(2))
    static let r1 = RevisionID(rawValue: id(3))
    static let r2 = RevisionID(rawValue: id(4))
    static let a = PageID(rawValue: id(5))
    static let b = PageID(rawValue: id(6))
    static let foreign = PageID(rawValue: id(7))
    static let operation = id(8)
    static let otherOperation = id(9)
    static let grantID = id(10)
    static let transactionID = id(11)
    static let hashA = String(repeating: "a", count: 64)
    static let hashB = String(repeating: "b", count: 64)
    static let now = Date(timeIntervalSince1970: 1_767_225_600)
    static let earlier = Date(timeIntervalSince1970: 1_767_225_000)
    static let later = Date(timeIntervalSince1970: 1_767_226_200)
    static let bookmark = Data([0, 1, 2, 250, 255])
    static let identity = SourceIdentity(resourceIdentifier: Data([1]), contentHash: hashA)
    static let binding = RevisionBinding(revisionID: r0, contentHash: hashA)
    static let destination = OutputDestinationIdentity(selectedResourceIdentity: Data([2]), existingFileIdentity: nil)
    static let replaceDestination = OutputDestinationIdentity(selectedResourceIdentity: Data([2]), existingFileIdentity: identity)
    static let stage = artifact()
    static let backup = artifact(id: id(13), path: "backup/old.pdf", hash: hashA)
    static let output = PublishedOutputReference(outputID: id(14), selectedResourceIdentity: Data([2]), contentHash: hashB)
    static let platform = CapabilityPlatform(operatingSystem: .macOS, majorVersion: 27, minorVersion: 0,
                                             architecture: .arm64, channel: .development)
    static let providerVersion = ProviderVersion(major: 1, minor: 0, patch: 0)

    static func revision(id: RevisionID = T009FoundationFixture.r0, parent: RevisionID? = nil,
                         hash: String = T009FoundationFixture.hashA, path: String? = nil, bytes: Int64 = 512,
                         pages: [PageID] = [T009FoundationFixture.a, T009FoundationFixture.b],
                         verification: VerificationState = .verified, schema: Int = 1) -> DocumentRevision {
        DocumentRevision(schemaVersion: schema, revisionID: id, parentRevisionID: parent, contentHash: hash,
            privateRelativePath: PrivateRelativePath(rawValue: path ?? (id == r0 ? "revisions/base.pdf" : "revisions/\(id.rawValue.uuidString).pdf")),
            byteCount: bytes, pageManifest: PageManifest(pageIDs: pages),
            createdAt: now, triggeringOperationID: operation, verificationState: verification)
    }

    static func session(source: DocumentSourceState = .source, sourceGrant: UUID? = T009FoundationFixture.grantID,
                        identity: SourceIdentity? = T009FoundationFixture.identity,
                        imported: RevisionID? = T009FoundationFixture.r0, current: RevisionID? = T009FoundationFixture.r0,
                        saved: RevisionID? = nil, revisions: [DocumentRevision] = [T009FoundationFixture.revision()],
                        pages: [PageID] = [T009FoundationFixture.a, T009FoundationFixture.b], dirty: Bool = false,
                        locked: Bool = false, permissionLocked: Bool = false) -> DocumentSession {
        DocumentSession(schemaVersion: 1, sessionID: sessionID, sourceState: source, sourceGrantID: sourceGrant,
            sourceIdentity: identity, importedRevisionID: imported, currentRevisionID: current, savedOutputRevisionID: saved,
            revisions: revisions, pageIDs: pages, titleForUI: "Synthetic fixture", dirty: dirty,
            lockState: locked ? .locked : .unlocked,
            permissionSnapshot: PermissionSnapshot(encrypted: true, locked: permissionLocked, authenticatedRole: .user,
                canCopy: true, canEdit: true, canAnnotate: true, canFill: true, canSign: true, canPrint: true), recoveryState: .none)
    }

    static func grant(id: UUID = T009FoundationFixture.grantID, role: FileGrantRole = .outputWrite,
                      identity: Data = Data([2]), stale: Bool = false,
                      count: Int = 0, expiry: FileGrantExpiryPolicy = .operation) -> FileGrant {
        FileGrant(schemaVersion: 1, grantID: id, role: role, bookmarkData: bookmark, selectedResourceIdentity: identity,
                  lastResolvedAt: now, stale: stale, acquisitionCount: count, expiryPolicy: expiry)
    }

    static func delta(new: RevisionID = T009FoundationFixture.r1, undo: RevisionID = T009FoundationFixture.r0,
                      pages: [PageID] = [T009FoundationFixture.a], resources: [UUID] = [],
                      preservation: PreservationReport = PreservationReport(preserved: [.pageOrder, .forms], lost: []),
                      warnings: [DomainWarning] = []) -> EditDelta {
        EditDelta(schemaVersion: 1, baseRevisionID: r0, newRevisionID: new, affectedPageIDs: pages,
                  affectedResourceIDs: resources, undoRevisionID: undo, preservationReport: preservation, warnings: warnings)
    }

    static func evidence(provider: CapabilityProvider = .pdfium, version: ProviderVersion = T009FoundationFixture.providerVersion,
                         platform: CapabilityPlatform = T009FoundationFixture.platform,
                         operation: CapabilityOperation = .extractPages) -> QualificationEvidenceReference {
        QualificationEvidenceReference(evidenceID: id(15), privateRelativePath: PrivateRelativePath(rawValue: "evidence/qualification.json"),
            operation: operation, format: .pdf, platform: platform, provider: provider, providerVersion: version)
    }

    static func capability(qualification: QualificationState = .qualified, status: CapabilityStatus = .ready,
                           reason: CapabilityReason? = nil, evidence: QualificationEvidenceReference? = T009FoundationFixture.evidence(),
                           limitations: [FidelityLimitation] = [], version: ProviderVersion = T009FoundationFixture.providerVersion) -> Capability {
        Capability(schemaVersion: 1, operation: .extractPages, format: .pdf, platform: platform, provider: .pdfium,
            providerVersion: version, qualificationState: qualification, status: status, reason: reason,
            fidelityLimitations: limitations, certificationEvidence: evidence)
    }

    static func artifact(id: UUID = T009FoundationFixture.id(12), path: String = "stage/new.pdf",
                         hash: String = T009FoundationFixture.hashB,
                         bytes: Int64 = 512) -> PrivateArtifactReference {
        PrivateArtifactReference(artifactID: id, privateRelativePath: PrivateRelativePath(rawValue: path), contentHash: hash, byteCount: bytes)
    }

    static func report(state: VerificationState = .verified, hash: String = T009FoundationFixture.hashB,
                       artifact: UUID = T009FoundationFixture.id(12)) -> OutputVerificationReport {
        OutputVerificationReport(artifactID: artifact, contentHash: hash, format: .pdf, state: state,
                                 independentEvidence: PrivateRelativePath(rawValue: "evidence/output.json"))
    }

    static func consent(transaction: UUID = T009FoundationFixture.transactionID, input: RevisionBinding = T009FoundationFixture.binding,
                        grant: UUID = T009FoundationFixture.grantID,
                        destination: OutputDestinationIdentity = T009FoundationFixture.replaceDestination) -> ReplaceConsentReceipt {
        ReplaceConsentReceipt(receiptID: id(16), transactionID: transaction, input: input, outputGrantID: grant,
                              destination: destination, confirmedAt: now)
    }

    static func transaction(state: PublicationState = .planned, intent: OutputIntent = .newCopy,
                            destination: OutputDestinationIdentity = T009FoundationFixture.destination, collision: OutputCollisionPolicy? = nil,
                            consent: ReplaceConsentReceipt? = nil, stage: PrivateArtifactReference? = nil,
                            verification: OutputVerificationReport? = nil, backup: PrivateArtifactReference? = nil,
                            published: PublishedOutputReference? = nil) -> OutputTransaction {
        OutputTransaction(schemaVersion: 1, transactionID: transactionID, input: binding, outputGrantID: grantID,
            intent: intent, destination: destination, collisionPolicy: collision ?? (intent == .newCopy ? .rejectExisting : .replaceConfirmed),
            consentReceipt: consent, stage: stage, expectedFormat: .pdf, verificationReport: verification,
            backupReference: backup, publicationState: state, publishedOutput: published)
    }

    static func recovery(phase: PublicationState = .staging, artifacts: [RecoveryArtifactReference] = [
        RecoveryArtifactReference(role: .stage, artifact: T009FoundationFixture.stage)
    ], output: PublishedOutputReference? = nil) -> RecoveryRecord {
        RecoveryRecord(schemaVersion: 1, transactionID: transactionID, revisionID: r0, phase: phase,
                       artifacts: artifacts, committedOutput: output)
    }

    private static func id(_ value: Int) -> UUID {
        // Bounded synthetic constants only; never runtime document input.
        UUID(uuidString: String(format: "90000000-0000-0000-0000-%012d", value))!
    }

    // Independent wire fixture; deliberately not generated by the production encoder.
    static let revisionJSON = #"""
    {
      "schemaVersion": 1,
      "revisionID": {"rawValue": "90000000-0000-0000-0000-000000000002"},
      "contentHash": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
      "privateRelativePath": {"rawValue": "revisions/base.pdf"},
      "byteCount": 512,
      "pageManifest": {"pageIDs": [
        {"rawValue": "90000000-0000-0000-0000-000000000005"},
        {"rawValue": "90000000-0000-0000-0000-000000000006"}
      ]},
      "createdAt": "2026-01-01T00:00:00Z",
      "triggeringOperationID": "90000000-0000-0000-0000-000000000008",
      "verificationState": "verified"
    }
    """#
}
