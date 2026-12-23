import AppKit
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import Observation
import PDFKit
import SwiftUI
import XCTest
@testable import LDUPdf

/// The app coordinator, signed reader worker, selected-source checks and
/// real new-copy publisher are exercised together.
@MainActor final class BatchCoordinatorTests: XCTestCase {
    func testLossyBatchDeclineAndAcceptPublishOnlyTheReviewedCandidate() async throws {
        let fixture = try await T101HostedFixture.open()
        addTeardownBlock {
            do { try await fixture.reader.finish() }
            catch { await fixture.remove(); throw error }
            await fixture.remove()
        }
        let pixels = Data([16, 48, 176, 208, 16, 48, 176, 208, 16, 48, 176, 208, 16, 48, 176, 208])
        let original = CompressionServiceTests.imagePDF(width: 4, height: 4, samples: pixels)
        let sourceURLs = ["decline.pdf", "accept.pdf"].map { fixture.root.appendingPathComponent($0) }
        var rows: [JobInput] = []
        var outputs: [FileAccessSelection] = []
        for (index, url) in sourceURLs.enumerated() {
            try original.write(to: url, options: .withoutOverwriting)
            let session = try await fixture.reader.open(.init(id: UUID(), selectedURL: url, role: .sourceRead))
            let input = try row(session, sequence: index + 1, name: "lossy-copy-\(index + 1).pdf")
            rows.append(input)
            outputs.append(fixture.output(input.outputName))
        }
        let outputURLs = try outputs.map { try XCTUnwrap($0.selectedOutputURL) }
        let settings = CompressionSettings.lossy(try .init(imageQuality: 1, maximumImageDPI: 36))
        let coordinator = try BatchCoordinator(application: .init(service: fixture.reader))
        var previews: [CompressionPreview] = []
        var reviewedRows: [JobInput] = []
        let ledger = try await coordinator.submit(job(rows, .compress(settings)), selections: .init(
            outputs: Dictionary(uniqueKeysWithValues: zip(rows.map(\.inputID), outputs.map { [$0] })),
            confirmLossyCompression: { input, preview in
                reviewedRows.append(input)
                previews.append(preview)
                XCTAssertEqual(preview.request.revisionID, input.source.revisionID)
                XCTAssertEqual(preview.request.settings, settings)
                XCTAssertEqual(preview.sourceSHA256, FoundationStageHostIO.hash(original))
                XCTAssertEqual(preview.sourceBytes, original.count)
                XCTAssertEqual(preview.image?.source.samples, pixels)
                XCTAssertEqual(preview.image?.candidate.samples, Data([32, 192, 32, 192]))
                for url in outputURLs { XCTAssertFalse(FileManager.default.fileExists(atPath: url.path)) }
                return input == rows[1]
            }
        ))

        XCTAssertEqual(reviewedRows, rows)
        XCTAssertEqual(ledger.aggregate, .partial)
        XCTAssertEqual(ledger.results.first?.outcome, .failed(.fidelityRequiresReview, committed: []))
        XCTAssertFalse(FileManager.default.fileExists(atPath: outputURLs[0].path))
        XCTAssertEqual(ledger.committedOutputs.count, 1)
        let receipt = try XCTUnwrap(ledger.committedOutputs.first)
        let accepted = try XCTUnwrap(previews.last)
        XCTAssertEqual(ledger.results.last?.outcome, .completed(.published([receipt])))
        XCTAssertEqual(receipt.inputIDs, [rows[1].inputID])
        XCTAssertEqual(receipt.identity.contentHash, accepted.candidateSHA256)
        try check(receipt, at: outputURLs[1], pages: 1)
        let saved = try Data(contentsOf: outputURLs[1])
        XCTAssertEqual(saved.count, accepted.candidateBytes)
        XCTAssertEqual(FoundationStageHostIO.hash(saved), accepted.candidateSHA256)
        for url in sourceURLs { XCTAssertEqual(try Data(contentsOf: url), original) }
    }

    func testLosslessBatchRefusesRepeatedDestinationAndPreservesFirstCopyAndSources() async throws {
        let fixture = try await T101HostedFixture.open()
        addTeardownBlock {
            do { try await fixture.reader.finish() }
            catch { await fixture.remove(); throw error }
            await fixture.remove()
        }
        let otherURL = fixture.root.appendingPathComponent("other.pdf")
        try fixture.bytes.write(to: otherURL, options: .withoutOverwriting)
        let other = try await fixture.reader.open(.init(id: UUID(), selectedURL: otherURL, role: .sourceRead))
        let first = try row(fixture.session, sequence: 1, name: "compressed.pdf")
        let second = try row(other, sequence: 2, name: "compressed.pdf")
        let job = try self.job([first, second], .compress(.lossless))
        let firstSelection = fixture.output(first.outputName), secondSelection = fixture.output(second.outputName)
        let coordinator = try BatchCoordinator(application: .init(service: fixture.reader))

        let ledger = try await coordinator.submit(job, selections: .init(outputs: [
            first.inputID: [firstSelection], second.inputID: [secondSelection]
        ]))

        XCTAssertEqual(ledger.aggregate, .partial)
        XCTAssertEqual(ledger.results.map(\.inputID), [first.inputID, second.inputID])
        XCTAssertEqual(ledger.results[1].outcome, .failed(.nameCollision, committed: []))
        let receipt = try XCTUnwrap(ledger.committedOutputs.first)
        XCTAssertEqual(ledger.results[0].outcome, .completed(.published([receipt])))
        XCTAssertEqual(ledger.committedOutputs.count, 1)
        XCTAssertEqual(receipt.inputIDs, [first.inputID])
        let url = try XCTUnwrap(firstSelection.selectedOutputURL)
        try check(receipt, at: url, pages: 2)
        let bytes = try Data(contentsOf: url)
        let retry = try self.job([try row(other, sequence: 1, name: first.outputName)], .compress(.lossless))
        let refused = try await coordinator.submit(retry, selections: .init(outputs: [retry.inputs[0].inputID: [secondSelection]]))
        XCTAssertEqual(refused.results.first?.outcome, .failed(.nameCollision, committed: []))
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        let sourceRow = try row(fixture.session, sequence: 1, name: fixture.source.lastPathComponent)
        let selfOverwrite = try self.job([sourceRow], .compress(.lossless))
        let selectedOriginal = FileAccessSelection(id: UUID(), selectedOutputURL: fixture.source)
        let blocked = try await coordinator.submit(selfOverwrite,
            selections: .init(outputs: [sourceRow.inputID: [selectedOriginal]]))
        XCTAssertEqual(blocked.results.first?.outcome, .failed(.nameCollision, committed: []))
        XCTAssertTrue(blocked.committedOutputs.isEmpty)
        XCTAssertEqual(FoundationStageHostIO.hash(try Data(contentsOf: fixture.source)), FoundationStageHostIO.hash(fixture.bytes))
        XCTAssertEqual(FoundationStageHostIO.hash(try Data(contentsOf: otherURL)), FoundationStageHostIO.hash(fixture.bytes))
    }

    #if DEBUG
    func testSessionBatchContinuesUndispatchedLosslessCompressionWithFreshCopy() async throws {
        let arrived = expectation(description: "First compression reached durable publication")
        let gate = BatchPublicationGate(arrived)
        let (fixture, application) = try await losslessBatchFixture(observer: gate)
        let coordinator = try BatchCoordinator(application: application)
        let otherURL = fixture.root.appendingPathComponent("other-source.pdf")
        try fixture.bytes.write(to: otherURL, options: .withoutOverwriting)
        let other = try await fixture.reader.open(.init(id: UUID(), selectedURL: otherURL, role: .sourceRead))
        let first = try row(fixture.session, sequence: 1, name: "first-compressed.pdf")
        let pending = try row(other, sequence: 2, name: "pending-compressed.pdf")
        let originalJob = try job([first, pending], .compress(.lossless))
        let firstOutput = fixture.output(first.outputName)
        let pendingOutput = fixture.output(pending.outputName)
        let firstURL = try XCTUnwrap(firstOutput.selectedOutputURL)
        let pendingURL = try XCTUnwrap(pendingOutput.selectedOutputURL)
        let client = fixture.reader.client
        let before = try client.qualificationSnapshot().submittedJobs
        let work = Task {
            try await coordinator.submit(originalJob, selections: .init(outputs: [
                first.inputID: [firstOutput], pending.inputID: [pendingOutput]
            ]))
        }
        await fulfillment(of: [arrived], timeout: 25)
        work.cancel()
        await gate.release()
        let original = try await work.value
        XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, before + 1)
        XCTAssertEqual(original.aggregate, .cancelled)
        XCTAssertEqual(original.results.map(\.inputID), [first.inputID, pending.inputID])
        let firstReceipt = try XCTUnwrap(original.committedOutputs.first)
        XCTAssertEqual(original.results.map(\.outcome), [
            .completed(.published([firstReceipt])), .skipped(.cancelled, disposition: .notStarted)
        ])
        try checkBatchPDF(firstReceipt, job: originalJob, input: first, output: firstOutput, labels: ["First", "Second"])
        let firstBytes = try Data(contentsOf: firstURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: pendingURL.path))

        let resumed = try BatchCoordinator(application: application)
        try await assertContinuationRefused(.permissionDenied, by: resumed,
            job: originalJob, input: pending, destination: pendingOutput)
        let receipt = try await continueLosslessBatch(originalJob, input: pending,
            destination: fixture.output("continued.pdf"), by: resumed, application: application)
        XCTAssertNotEqual(receipt.receiptID, firstReceipt.receiptID)
        try await assertContinuationRefused(.revisionConflict, by: coordinator,
            job: originalJob, input: first, destination: fixture.output("duplicate-first.pdf"))
        XCTAssertEqual(application.batchResults(jobID: originalJob.jobID), original.results)
        XCTAssertEqual(try readBatchArtifact(firstReceipt, job: originalJob, input: first, at: firstURL), firstBytes)
        XCTAssertEqual(try Data(contentsOf: otherURL), fixture.bytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: pendingURL.path))
    }

    func testSessionBatchRetriesKnownPreflightLosslessCompressionCollisionWithFreshCopy() async throws {
        let (fixture, application) = try await losslessBatchFixture()
        let coordinator = try BatchCoordinator(application: application)
        let input = try row(fixture.session, sequence: 1, name: "occupied.pdf")
        let originalJob = try job([input], .compress(.lossless))
        let occupied = fixture.output(input.outputName)
        let occupiedURL = try XCTUnwrap(occupied.selectedOutputURL)
        let sentinel = Data("Already here".utf8)
        try sentinel.write(to: occupiedURL, options: .withoutOverwriting)
        let client = fixture.reader.client
        let before = try client.qualificationSnapshot().submittedJobs
        let original = try await coordinator.submit(originalJob,
            selections: .init(outputs: [input.inputID: [occupied]]))
        XCTAssertEqual(original.results.map(\.outcome), [.failed(.nameCollision, committed: [])])
        XCTAssertTrue(original.committedOutputs.isEmpty)
        XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, before)

        _ = try await continueLosslessBatch(originalJob, input: input,
            destination: fixture.output("retried.pdf"), by: BatchCoordinator(application: application),
            application: application)
        XCTAssertEqual(application.batchResults(jobID: originalJob.jobID), original.results)
        XCTAssertEqual(try Data(contentsOf: occupiedURL), sentinel)
    }

    func testSessionBatchRejectsSubstitutedSourceForLosslessCompressionRetry() async throws {
        let (fixture, application) = try await losslessBatchFixture()
        let coordinator = try BatchCoordinator(application: application)
        let selected = fixture.root.appendingPathComponent("retry-source.pdf")
        try fixture.bytes.write(to: selected, options: .withoutOverwriting)
        let session = try await fixture.reader.open(.init(id: UUID(), selectedURL: selected, role: .sourceRead))
        let input = try row(session, sequence: 1, name: "occupied.pdf")
        let originalJob = try job([input], .compress(.lossless))
        let occupied = fixture.output(input.outputName)
        let occupiedURL = try XCTUnwrap(occupied.selectedOutputURL)
        let sentinel = Data("Already here".utf8)
        try sentinel.write(to: occupiedURL, options: .withoutOverwriting)
        let client = fixture.reader.client
        let before = try client.qualificationSnapshot().submittedJobs
        let original = try await coordinator.submit(originalJob,
            selections: .init(outputs: [input.inputID: [occupied]]))
        XCTAssertEqual(original.results.map(\.outcome), [.failed(.nameCollision, committed: [])])
        XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, before)

        // Keep the original inode alive while presenting the same PDF bytes at the selected path.
        let displaced = fixture.root.appendingPathComponent("displaced-source.pdf")
        try FileManager.default.moveItem(at: selected, to: displaced)
        try fixture.bytes.write(to: selected, options: .withoutOverwriting)
        let destination = fixture.output("substituted-retry.pdf")
        let url = try XCTUnwrap(destination.selectedOutputURL)
        let newJobID = UUID()
        do {
            let retry = try await coordinator.continueBatch(jobID: originalJob.jobID, inputID: input.inputID,
                newJobID: newJobID, newInputID: UUID(), idempotencyKey: UUID(), destination: destination)
            XCTAssertEqual(retry.results.map(\.outcome), [.failed(.sourceChanged, committed: [])])
            XCTAssertTrue(retry.committedOutputs.isEmpty)
        } catch {
            XCTAssertEqual((error as? OperationError)?.code, .sourceChanged)
            XCTAssertNil(application.batchResults(jobID: newJobID))
        }
        XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(application.batchResults(jobID: originalJob.jobID), original.results)
        XCTAssertEqual(try Data(contentsOf: selected), fixture.bytes)
        XCTAssertEqual(try Data(contentsOf: displaced), fixture.bytes)
        XCTAssertEqual(try Data(contentsOf: occupiedURL), sentinel)
    }

    func testSessionBatchRefusesLosslessCompressionRetryAfterLatePublicationCollision() async throws {
        let observer = BatchLateCollisionObserver(checkpoint: .beforeAtomicPublish)
        let (fixture, application) = try await losslessBatchFixture(observer: observer)
        let coordinator = try BatchCoordinator(application: application)
        let input = try row(fixture.session, sequence: 1, name: "late-collision.pdf")
        let originalJob = try job([input], .compress(.lossless))
        let occupied = fixture.output(input.outputName)
        let occupiedURL = try XCTUnwrap(occupied.selectedOutputURL)
        let sentinel = Data("Arrived at atomic publication".utf8)
        XCTAssertFalse(FileManager.default.fileExists(atPath: occupiedURL.path))
        await observer.arm(destination: occupiedURL, contents: sentinel)
        let client = fixture.reader.client
        let before = try client.qualificationSnapshot().submittedJobs
        let original = try await coordinator.submit(originalJob,
            selections: .init(outputs: [input.inputID: [occupied]]))
        XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, before + 1)
        XCTAssertEqual(original.results.map(\.outcome), [.failed(.nameCollision, committed: [])])
        XCTAssertTrue(original.committedOutputs.isEmpty)
        XCTAssertEqual(try Data(contentsOf: occupiedURL), sentinel)

        let retryJobID = UUID()
        try await assertContinuationRefused(.revisionConflict, by: coordinator,
            job: originalJob, input: input, destination: fixture.output("late-retry.pdf"), newJobID: retryJobID)
        XCTAssertNil(application.batchResults(jobID: retryJobID))
        XCTAssertEqual(application.batchResults(jobID: originalJob.jobID), original.results)
        XCTAssertEqual(try Data(contentsOf: occupiedURL), sentinel)
    }

    private func losslessBatchFixture(observer: any FileAccessIOObserver = FileAccessNoopIOObserver())
        async throws -> (T101HostedFixture, ReaderApplicationState) {
        let fixture = try await T101HostedFixture.open(ioObserver: observer)
        addTeardownBlock {
            do {
                try await fixture.reader.finish()
                XCTAssertEqual(try Data(contentsOf: fixture.source), fixture.bytes)
            } catch {
                await fixture.remove()
                throw error
            }
            await fixture.remove()
        }
        return (fixture, ReaderApplicationState(service: fixture.reader))
    }

    private func continueLosslessBatch(_ original: BatchJob, input: JobInput, destination: FileAccessSelection,
                                       by coordinator: BatchCoordinator,
                                       application: ReaderApplicationState) async throws -> BatchOutputReceipt {
        let url = try XCTUnwrap(destination.selectedOutputURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let newJobID = UUID(), newInputID = UUID(), newKey = UUID()
        let client = coordinator.reader.client
        let before = try client.qualificationSnapshot().submittedJobs
        let continued = try await coordinator.continueBatch(jobID: original.jobID, inputID: input.inputID,
            newJobID: newJobID, newInputID: newInputID, idempotencyKey: newKey, destination: destination)
        XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, before + 1)
        XCTAssertEqual(continued.job.jobID, newJobID)
        XCTAssertEqual(continued.job.request.idempotencyKey, newKey)
        XCTAssertEqual(continued.job.intent.operation, .compress(.lossless))
        XCTAssertEqual(continued.results.map(\.inputID), [newInputID])
        let successor = try XCTUnwrap(continued.job.inputs.first)
        XCTAssertEqual(successor.inputID, newInputID)
        XCTAssertEqual(successor.source, input.source)
        XCTAssertEqual(successor.selection, input.selection)
        XCTAssertEqual(successor.outputName, url.lastPathComponent)
        XCTAssertEqual(continued.aggregate, .success)
        let receipt = try XCTUnwrap(continued.committedOutputs.first)
        XCTAssertEqual(continued.results.map(\.outcome), [.completed(.published([receipt]))])
        try checkBatchPDF(receipt, job: continued.job, input: successor, output: destination, labels: ["First", "Second"])
        let bytes = try Data(contentsOf: url)

        let replay = try BatchCoordinator(application: application)
        let replayJobID = UUID()
        let duplicate = FileAccessSelection(id: UUID(), selectedOutputURL: url.deletingLastPathComponent()
            .appendingPathComponent("duplicate-predecessor.pdf"))
        try await assertContinuationRefused(.revisionConflict, by: replay,
            job: original, input: input, destination: duplicate, newJobID: replayJobID)
        XCTAssertNil(application.batchResults(jobID: replayJobID))
        XCTAssertEqual(application.batchResults(jobID: newJobID), continued.results)
        XCTAssertEqual(try readBatchArtifact(receipt, job: continued.job, input: successor, at: url), bytes)
        return receipt
    }
    #endif

    func testGroupedMergeUsesInputOrderAndOneSharedReceipt() async throws {
        let fixture = try await pageFixture()
        let rows = [try row(fixture.b, sequence: 1, name: "merged.pdf"),
                    try row(fixture.a, sequence: 2, name: "merged.pdf")]
        let job = try self.job(rows, .merge)
        let output = fixture.output("merged.pdf")
        let ledger = try await fixture.coordinator.submit(job, selections: .init(mergeOutput: output))
        XCTAssertEqual(ledger.aggregate, .success)
        XCTAssertEqual(ledger.committedOutputs.count, 1)
        let receipt = try XCTUnwrap(ledger.committedOutputs.first)
        XCTAssertEqual(receipt.inputIDs, rows.map(\.inputID))
        XCTAssertEqual(ledger.results.map(\.committedOutputs), [[receipt], [receipt]])
        let url = try XCTUnwrap(output.selectedOutputURL)
        try check(receipt, at: url, pages: 6)
        let merged = try XCTUnwrap(PDFDocument(url: url))
        let expected = [T048SyntheticPDF.b1, T048SyntheticPDF.b2, T048SyntheticPDF.a1,
                        T048SyntheticPDF.a2, T048SyntheticPDF.a3, T048SyntheticPDF.a4]
        XCTAssertEqual((0..<merged.pageCount).map { merged.page(at: $0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) },
                       expected.map { Optional($0.label) })
    }

    func testTwoOutputMoveBindsReceiptsToPairedCommittedRevisions() async throws {
        let fixture = try await pageFixture()
        let selected = [fixture.a.pageIDs[3], fixture.a.pageIDs[1]]
        let input = try row(fixture.a, sequence: 1, name: "remaining.pdf", selection: .pages(selected))
        let target = try binding(fixture.b)
        let job = try self.job([input], .move(destination: target, at: 1))
        let outputs = [fixture.output(input.outputName), fixture.output("received.pdf")]
        let ledger = try await fixture.coordinator.submit(job, selections: .init(outputs: [input.inputID: outputs]))
        let evidence = try XCTUnwrap(ledger.results.first?.moveEvidence)
        XCTAssertEqual(ledger.aggregate, .success)
        XCTAssertEqual(evidence.transaction.outcome, .committed)
        XCTAssertEqual(evidence.transaction.movedOccurrences.map(\.sourcePageID), selected)
        XCTAssertEqual(ledger.committedOutputs.count, 2)
        XCTAssertEqual(ledger.committedOutputs.compactMap(\.resultRevision), [evidence.source.binding, evidence.destination.binding])
        let source = try await fixture.reader.snapshot(session: fixture.a.sessionID)
        let destination = try await fixture.reader.snapshot(session: fixture.b.sessionID)
        XCTAssertEqual(source.currentRevisionID, evidence.source.binding.revisionID)
        XCTAssertEqual(destination.currentRevisionID, evidence.destination.binding.revisionID)
        for (receipt, output) in zip(ledger.committedOutputs, outputs) {
            try check(receipt, at: XCTUnwrap(output.selectedOutputURL), pages: receipt.name == input.outputName ? 2 : 4)
        }
    }

    func testMultiInputInsertChainsOnlyThePrecedingTargetRevision() async throws {
        let fixture = try await pageFixture()
        let other = try await openBatchPageSource([T048SyntheticPDF.a3, T048SyntheticPDF.a4],
                                                  named: "other.pdf", in: fixture)
        let first = try row(fixture.a, sequence: 1, name: "insert-first.pdf", selection: .pages([fixture.a.pageIDs[0]]))
        let second = try row(other, sequence: 2, name: "insert-second.pdf", selection: .pages([other.pageIDs[1]]))
        let target = try binding(fixture.b)
        let job = try job([first, second], .insert(destination: target, at: 1))
        let firstOutput = fixture.output(first.outputName)
        let secondOutput = fixture.output(second.outputName)
        let ledger = try await fixture.coordinator.submit(job, selections: .init(outputs: [
            first.inputID: [firstOutput], second.inputID: [secondOutput]
        ]))
        XCTAssertEqual(ledger.aggregate, .success, "\(ledger.results.map(\.outcome))")
        let firstReceipt = try XCTUnwrap(ledger.results[0].committedOutputs.first)
        let secondReceipt = try XCTUnwrap(ledger.results[1].committedOutputs.first)
        try checkBatchPDF(firstReceipt, job: job, input: first, output: firstOutput,
                          labels: ["T048 B1", "T048 A1", "T048 B2"])
        try checkBatchPDF(secondReceipt, job: job, input: second, output: secondOutput,
                          labels: ["T048 B1", "T048 A4", "T048 A1", "T048 B2"])
        let current = try await fixture.reader.snapshot(session: target.sessionID)
        let firstCommit = try XCTUnwrap(current.revisions.first { $0.contentHash == firstReceipt.identity.contentHash })
        let secondCommit = try XCTUnwrap(current.revisions.first { $0.contentHash == secondReceipt.identity.contentHash })
        XCTAssertEqual(firstCommit.parentRevisionID, target.revisionID)
        XCTAssertEqual(secondCommit.parentRevisionID, firstCommit.revisionID)
        XCTAssertEqual(current.currentRevisionID, secondCommit.revisionID)
        let firstSource = try await fixture.reader.snapshot(session: first.source.sessionID)
        let secondSource = try await fixture.reader.snapshot(session: second.source.sessionID)
        XCTAssertEqual(firstSource.currentRevisionID, first.source.revisionID)
        XCTAssertEqual(secondSource.currentRevisionID, second.source.revisionID)
    }

    func testMultiInputMoveChainsPairedCommitsAndPublishesBothCopiesPerRow() async throws {
        let fixture = try await pageFixture()
        let other = try await openBatchPageSource([T048SyntheticPDF.a3, T048SyntheticPDF.a4],
                                                  named: "other.pdf", in: fixture)
        let first = try row(fixture.a, sequence: 1, name: "remaining-first.pdf", selection: .pages([fixture.a.pageIDs[0]]))
        let second = try row(other, sequence: 2, name: "remaining-second.pdf", selection: .pages([other.pageIDs[1]]))
        let target = try binding(fixture.b)
        let job = try job([first, second], .move(destination: target, at: 1))
        let firstOutputs = [fixture.output(first.outputName), fixture.output("received-first.pdf")]
        let secondOutputs = [fixture.output(second.outputName), fixture.output("received-second.pdf")]
        let ledger = try await fixture.coordinator.submit(job, selections: .init(outputs: [
            first.inputID: firstOutputs, second.inputID: secondOutputs
        ]))
        XCTAssertEqual(ledger.aggregate, .success, "\(ledger.results.map(\.outcome))")
        XCTAssertEqual(ledger.committedOutputs.count, 4)
        let expected = [
            [["T048 A2", "T048 A3", "T048 A4"], ["T048 B1", "T048 A1", "T048 B2"]],
            [["T048 A3"], ["T048 B1", "T048 A4", "T048 A1", "T048 B2"]]
        ]
        let selectedPages = [fixture.a.pageIDs[0], other.pageIDs[1]]
        var expectedBase = target
        for (index, input) in [first, second].enumerated() {
            let result = ledger.results[index]
            let evidence = try XCTUnwrap(result.moveEvidence)
            XCTAssertEqual(evidence.transaction.outcome, .committed)
            XCTAssertEqual(evidence.transaction.documents.map(\.baseRevisionID),
                           [input.source.revisionID, expectedBase.revisionID])
            XCTAssertEqual(evidence.transaction.movedOccurrences.map(\.sourcePageID), [selectedPages[index]])
            let receipts = result.committedOutputs
            XCTAssertEqual(receipts.map(\.resultRevision), [evidence.source.binding, evidence.destination.binding])
            let outputs = index == 0 ? firstOutputs : secondOutputs
            for (file, receipt) in receipts.enumerated() {
                try checkBatchPDF(receipt, job: job, input: input, output: outputs[file], labels: expected[index][file])
            }
            let source = try await fixture.reader.snapshot(session: input.source.sessionID)
            XCTAssertEqual(source.currentRevisionID, evidence.source.binding.revisionID)
            expectedBase = evidence.destination.binding
        }
        let current = try await fixture.reader.snapshot(session: target.sessionID)
        XCTAssertEqual(current.currentRevisionID, expectedBase.revisionID)
    }

    func testMultiInputInsertStopsAfterUnrelatedTargetEditBetweenRows() async throws {
        let observer = BatchBetweenRowsObserver()
        let fixture = try await pageFixture(observer: observer)
        let other = try await openBatchPageSource([T048SyntheticPDF.a3, T048SyntheticPDF.a4],
                                                  named: "other.pdf", in: fixture)
        let last = try await openBatchPageSource([T048SyntheticPDF.b1], named: "last.pdf", in: fixture)
        let rows = try [fixture.a, other, last].enumerated().map { index, session in
            try row(session, sequence: index + 1, name: "insert-\(index + 1).pdf",
                    selection: .pages([session.pageIDs[0]]))
        }
        let target = try binding(fixture.b)
        let job = try job(rows, .insert(destination: target, at: 1))
        let outputs = rows.map { fixture.output($0.outputName) }
        let urls = try outputs.map { try XCTUnwrap($0.selectedOutputURL) }
        let reader = fixture.reader
        let targetPage = fixture.b.pageIDs[0]
        await observer.arm(jobID: job.jobID, after: urls[0]) {
            let session = try await reader.snapshot(session: target.sessionID)
            let base = try XCTUnwrap(session.currentRevisionID)
            XCTAssertNotEqual(base, target.revisionID)
            let selected = PageSelection(source: .init(sessionID: target.sessionID, revisionID: base),
                                         range: .init(pageIDs: [targetPage]))
            let edit = try await reader.pages(.init(operationID: UUID(), sessionID: target.sessionID,
                expectedRevisionID: base, command: .pages(command: .rotate(selection: selected, degrees: 90)),
                idempotencyKey: UUID()))
            if let failure = edit.failure { throw failure }
            let revision = try XCTUnwrap(edit.session?.currentRevisionID)
            XCTAssertNotEqual(revision, base)
            return revision
        }

        let selections = BatchCoordinator.Selections(outputs: Dictionary(uniqueKeysWithValues:
            zip(rows.map(\.inputID), outputs.map { [$0] })))
        let ledger = try await fixture.coordinator.submit(job, selections: selections)
        XCTAssertEqual(ledger.aggregate, .partial, "\(ledger.results.map(\.outcome))")
        XCTAssertEqual(ledger.results[1].outcome, .failed(.revisionConflict, committed: []))
        XCTAssertEqual(ledger.results[2].outcome, .skipped(.revisionConflict, disposition: .notStarted))
        let unrelatedRevision = await observer.editedRevision
        let revision = try XCTUnwrap(unrelatedRevision)
        let current = try await reader.snapshot(session: target.sessionID)
        XCTAssertEqual(current.currentRevisionID, revision)
        XCTAssertEqual(ledger.committedOutputs.count, 1)
        let receipt = try XCTUnwrap(ledger.committedOutputs.first)
        let firstCommit = try XCTUnwrap(current.revisions.first { $0.contentHash == receipt.identity.contentHash })
        let unrelatedCommit = try XCTUnwrap(current.revisions.first { $0.revisionID == revision })
        XCTAssertEqual(firstCommit.parentRevisionID, target.revisionID)
        XCTAssertEqual(unrelatedCommit.parentRevisionID, firstCommit.revisionID)
        try checkBatchPDF(receipt, job: job, input: rows[0], output: outputs[0],
                          labels: ["T048 B1", "T048 A1", "T048 B2"])
        XCTAssertTrue(urls.dropFirst().allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        let published = try Data(contentsOf: urls[0])
        do {
            _ = try await fixture.coordinator.submit(job, selections: selections)
            XCTFail("The interrupted job was accepted again")
        } catch {
            XCTAssertEqual((error as? OperationError)?.code, .revisionConflict)
        }
        XCTAssertEqual(try Data(contentsOf: urls[0]), published)
        XCTAssertTrue(urls.dropFirst().allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
    }

    func testCreateUsesSelectedCanonicalPDFAndPublishesOnlyAfterReview() async throws {
        let pages = [T048SyntheticPDF.a1, T048SyntheticPDF.b1]
        let fixture = try await pageFixture(sourcePages: pages)
        let input = try row(fixture.a, sequence: 1, name: "created.pdf")
        let output = fixture.output(input.outputName)
        let url = try XCTUnwrap(output.selectedOutputURL)
        let selected = try await fixture.reader.selectedSource(fixture.a, operationID: UUID()).0
        var selections = BatchCoordinator.Selections(outputs: [input.inputID: [output]],
            creationSources: [input.inputID: selected])

        let missingReview = try await fixture.coordinator.submit(job([input], .create(outputMode: .singlePDF)),
                                                                  selections: selections)
        XCTAssertEqual(missingReview.results.first?.outcome, .failed(.fidelityRequiresReview, committed: []))
        var reviews = 0
        var acceptedHash: String?
        selections.reviewCreation = { row, review in
            reviews += 1
            XCTAssertEqual(row, input)
            XCTAssertEqual(review.destinationID, output.id)
            XCTAssertEqual(review.candidate.pageCounts, [pages.count])
            XCTAssertTrue(review.candidate.fidelity.joined().contains { $0.state == .requiresReview })
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
            acceptedHash = review.candidate.artifact.contentHash
            return reviews == 2
        }
        let declined = try await fixture.coordinator.submit(job([input], .create(outputMode: .singlePDF)),
                                                             selections: selections)
        XCTAssertEqual(declined.results.first?.outcome, .failed(.fidelityRequiresReview, committed: []))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let approved = try await fixture.coordinator.submit(job([input], .create(outputMode: .singlePDF)),
                                                             selections: selections)
        XCTAssertEqual(reviews, 2)
        XCTAssertEqual(approved.aggregate, .success)
        let receipt = try XCTUnwrap(approved.committedOutputs.first)
        XCTAssertEqual(receipt.identity.contentHash, acceptedHash)
        try check(receipt, at: url, pages: pages.count)
        let pdf = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertEqual((0..<pdf.pageCount).compactMap { pdf.page(at: $0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) },
                       pages.map(\.label))
        let current = try await fixture.reader.snapshot(session: fixture.a.sessionID)
        XCTAssertEqual(current, fixture.a)
    }

    func testCreateRefusesSubstitutedSelectionAndEditedCanonicalRevision() async throws {
        let fixture = try await pageFixture(sourcePages: [T048SyntheticPDF.a1, T048SyntheticPDF.b1])
        let selected = try await fixture.reader.selectedSource(fixture.a, operationID: UUID()).0
        let original = try XCTUnwrap(selected.selectedURL)
        let alias = fixture.root.appendingPathComponent("matching-bytes.pdf")
        try FileManager.default.copyItem(at: original, to: alias)
        let input = try row(fixture.a, sequence: 1, name: "refused.pdf")
        let output = fixture.output(input.outputName)
        var selections = BatchCoordinator.Selections(outputs: [input.inputID: [output]], reviewCreation: { _, _ in
            XCTFail("An unbound revision reached review")
            return true
        })
        for invalid in [nil, .init(id: UUID(), selectedURL: original, role: .sourceRead),
                        .init(id: selected.id, selectedURL: alias, role: .sourceRead)] as [FileAccessSelection?] {
            selections.creationSources[input.inputID] = invalid
            let result = try await fixture.coordinator.submit(job([input], .create(outputMode: .singlePDF)),
                                                               selections: selections)
            XCTAssertEqual(result.results.first?.outcome, .failed(.permissionDenied, committed: []))
        }

        let pages = fixture.coordinator.pageSelection(input.source, pages: [fixture.a.pageIDs[0]])
        let edit = fixture.coordinator.command(.pages(command: .delete(selection: pages)), on: input.source)
        var changedSession: DocumentSession?
        selections.creationSources[input.inputID] = selected
        selections.reviewCreation = { _, _ in
            let edited = try await fixture.reader.pages(edit)
            XCTAssertNil(edited.failure)
            changedSession = try XCTUnwrap(edited.session)
            return true
        }
        let stale = try await fixture.coordinator.submit(job([input], .create(outputMode: .singlePDF)), selections: selections)
        XCTAssertEqual(stale.results.first?.outcome, .failed(.revisionConflict, committed: []))
        let changed = try XCTUnwrap(changedSession)
        let changedRevision = try XCTUnwrap(changed.currentRevisionID)
        let canonical = try await fixture.reader.presentationSnapshot(session: changed.sessionID, revision: changedRevision)
        XCTAssertNotEqual(canonical.contentHash, FoundationStageHostIO.hash(try Data(contentsOf: original)))
        let editedInput = try row(changed, sequence: 1, name: input.outputName)
        selections.outputs = [editedInput.inputID: [output]]
        selections.creationSources = [editedInput.inputID: selected]
        selections.reviewCreation = { _, _ in XCTFail("Edited bytes reached review"); return true }
        let result = try await fixture.coordinator.submit(job([editedInput], .create(outputMode: .singlePDF)),
                                                           selections: selections)
        XCTAssertEqual(result.results.first?.outcome, .failed(.providerUnqualified, committed: []))
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(output.selectedOutputURL).path))
    }

    func testBatchCreatePublishesSelectedTextBlankRowsAndExplicitPasteInOrder() async throws {
        let (root, coordinator) = try createFixture()
        let text = "Selected batch text"
        let original = Data(text.utf8)
        let source = root.appendingPathComponent("selected.txt")
        try original.write(to: source, options: .withoutOverwriting)
        addTeardownBlock { XCTAssertEqual(try Data(contentsOf: source), original) }
        let selection = FileAccessSelection(id: UUID(), selectedURL: source, role: .sourceRead)
        let paste = "Explicit batch paste"
        let urls = ["small.pdf", "selected.pdf", "large.pdf", "pasted.pdf"].map { root.appendingPathComponent($0) }
        let inputs: [PDFCreationCoordinator.Input] = [
            .blank(width: 144, height: 216),
            .selected(.init(selection: selection, format: .txt)),
            .blank(width: 252, height: 360),
            .paste(.text, Data(paste.utf8))
        ]
        let rows = zip(inputs, urls).map { input, url in
            BatchCoordinator.CreateRow(inputID: UUID(), input: input,
                destination: .init(id: UUID(), selectedOutputURL: url))
        }
        let job = try BatchCoordinator.CreateJob(rows: rows)
        var reviewedHashes: [UUID: String] = [:]
        let results = try await coordinator.submitCreate(job) { row, review in
            let index = try XCTUnwrap(rows.firstIndex { $0.inputID == row.inputID })
            XCTAssertEqual(review.destinationID, row.destination.id)
            XCTAssertEqual(review.candidate.pageCounts, [1])
            XCTAssertNil(reviewedHashes.updateValue(review.candidate.artifact.contentHash, forKey: row.inputID))
            for url in urls.prefix(index) { XCTAssertTrue(FileManager.default.fileExists(atPath: url.path)) }
            for url in urls.dropFirst(index) { XCTAssertFalse(FileManager.default.fileExists(atPath: url.path)) }
            if index == 1 {
                XCTAssertTrue(review.candidate.fidelity.joined().contains { $0.state != .observed })
            }
            return true
        }
        XCTAssertNotNil(reviewedHashes[rows[1].inputID])
        XCTAssertEqual(results.map(\.inputID), rows.map(\.inputID))
        XCTAssertEqual(results.count, urls.count)
        for (index, result) in results.enumerated() where urls.indices.contains(index) {
            let receipt = try XCTUnwrap(result.committedOutputs.first)
            XCTAssertEqual(result.jobID, job.jobID)
            XCTAssertEqual(result.outcome, .completed(.published([receipt])))
            XCTAssertEqual(receipt.jobID, job.jobID)
            XCTAssertEqual(receipt.inputIDs, [rows[index].inputID])
            XCTAssertNil(receipt.resultRevision)
            if let hash = reviewedHashes[result.inputID] { XCTAssertEqual(receipt.identity.contentHash, hash) }
            let url = urls[index]
            try check(receipt, at: url, pages: 1)
            var metadata = stat()
            XCTAssertEqual(lstat(url.path, &metadata), 0)
            XCTAssertEqual(receipt.identity.resourceIdentifier, FoundationStageHostIO.identity(metadata))
            let pdf = try XCTUnwrap(PDFDocument(url: url))
            let page = try XCTUnwrap(pdf.page(at: 0))
            switch index {
            case 0, 2:
                let expected = index == 0 ? CGSize(width: 144, height: 216) : CGSize(width: 252, height: 360)
                XCTAssertEqual(page.bounds(for: .mediaBox).size, expected)
                XCTAssertTrue(page.string?.isEmpty ?? true)
            case 1: XCTAssertTrue(page.string?.contains(text) == true)
            default: XCTAssertTrue(page.string?.contains(paste) == true)
            }
        }
    }

    func testBatchCreateRefusesUnqualifiedTextOptionsAndDeclinedFidelity() async throws {
        let (root, coordinator) = try createFixture()
        let original = Data("Review this selected text".utf8)
        let source = root.appendingPathComponent("review.txt")
        try original.write(to: source, options: .withoutOverwriting)
        addTeardownBlock { XCTAssertEqual(try Data(contentsOf: source), original) }
        let selection = FileAccessSelection(id: UUID(), selectedURL: source, role: .sourceRead)
        let url = root.appendingPathComponent("unpublished.pdf")
        let destination = FileAccessSelection(id: UUID(), selectedOutputURL: url)
        let unsupported = BatchCoordinator.CreateRow(inputID: UUID(),
            input: .selected(.init(selection: selection, format: .txt,
                textLayout: .init(encoding: "UTF-8", font: "Helvetica", size: 18, width: 612, height: 792))),
            destination: destination)
        let unqualified = try await coordinator.submitCreate(.init(rows: [unsupported])) { _, _ in
            XCTFail("Unsupported text layout reached review")
            return true
        }
        XCTAssertEqual(unqualified.map(\.outcome), [.failed(.unsupportedContent, committed: [])])
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))

        let supported = BatchCoordinator.CreateRow(inputID: UUID(),
            input: .selected(.init(selection: selection, format: .txt)), destination: destination)
        var reviews = 0
        let declined = try await coordinator.submitCreate(.init(rows: [supported])) { row, review in
            reviews += 1
            XCTAssertEqual(row.inputID, supported.inputID)
            XCTAssertEqual(review.destinationID, destination.id)
            XCTAssertTrue(review.candidate.fidelity.joined().contains { $0.state != .observed })
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
            return false
        }
        XCTAssertEqual(reviews, 1)
        XCTAssertEqual(declined.map(\.outcome), [.failed(.fidelityRequiresReview, committed: [])])
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testBatchCreateRefusesExistingDestinationAndKeepsFirstCopy() async throws {
        let (root, coordinator) = try createFixture()
        let first = root.appendingPathComponent("first.pdf")
        let occupied = root.appendingPathComponent("occupied.pdf")
        let sentinel = Data("Existing destination".utf8)
        try sentinel.write(to: occupied, options: .withoutOverwriting)
        addTeardownBlock { XCTAssertEqual(try Data(contentsOf: occupied), sentinel) }
        let rows = [first, occupied].map { url in
            BatchCoordinator.CreateRow(inputID: UUID(), input: .blank(width: 144, height: 216),
                destination: .init(id: UUID(), selectedOutputURL: url))
        }
        let job = try BatchCoordinator.CreateJob(rows: rows)
        let results = try await coordinator.submitCreate(job) { _, _ in true }
        let receipt = try XCTUnwrap(results.first?.committedOutputs.first)
        XCTAssertEqual(results.map(\.inputID), rows.map(\.inputID))
        XCTAssertEqual(results.map(\.outcome), [.completed(.published([receipt])), .failed(.nameCollision, committed: [])])
        XCTAssertEqual(receipt.jobID, job.jobID)
        XCTAssertEqual(receipt.inputIDs, [rows[0].inputID])
        try check(receipt, at: first, pages: 1)
    }

    func testBatchBlankCreateKeepsVerifiedReceiptWhenPublicationStageCleanupFails() async throws {
        let observer = BatchPublicationCleanupFault()
        let (root, coordinator) = try createFixture(observer: observer)
        let url = root.appendingPathComponent("verified-blank.pdf")
        let next = root.appendingPathComponent("unstarted.pdf")
        let job = try BatchCoordinator.CreateJob(rows: [url, next].map {
            .init(inputID: UUID(), input: .blank(width: 144, height: 216),
                  destination: .init(id: UUID(), selectedOutputURL: $0))
        })
        let first = try XCTUnwrap(job.rows.first)
        var reviewed: WorkerStageReceipt?
        let results = try await coordinator.submitCreate(job) { row, review in
            XCTAssertEqual(row.inputID, first.inputID)
            XCTAssertEqual(review.destinationID, first.destination.id)
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
            reviewed = review.candidate.artifact
            await observer.arm(workspace: coordinator.reader.workspaceURL, destination: url)
            return true
        }

        let injected = await observer.injected
        let fault = try XCTUnwrap(injected)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fault.payload.path))
        let bytes = try Data(contentsOf: url)
        XCTAssertEqual(bytes, fault.publishedBytes)
        let receipt = try XCTUnwrap(results.first?.committedOutputs.first)
        XCTAssertEqual(results.map(\.outcome), [
            .failed(.recoveryRequired, committed: [receipt]),
            .skipped(.recoveryRequired, disposition: .notStarted)
        ])
        XCTAssertEqual(receipt.receiptID, fault.operationID)
        XCTAssertEqual(receipt.jobID, job.jobID)
        XCTAssertEqual(receipt.inputIDs, [first.inputID])
        XCTAssertNil(receipt.resultRevision)
        XCTAssertEqual(receipt.identity.contentHash, reviewed?.contentHash)
        XCTAssertEqual(receipt.byteCount, reviewed?.byteCount)
        var metadata = stat()
        XCTAssertEqual(lstat(url.path, &metadata), 0)
        XCTAssertEqual(receipt.identity.resourceIdentifier, FoundationStageHostIO.identity(metadata))
        try check(receipt, at: url, pages: 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: next.path))
        XCTAssertTrue(coordinator.reader.client.foundationDrained)
    }

    func testBatchCreateUsesOnlyExplicitSelectedHTMLAsset() async throws {
        let (root, coordinator) = try createFixture()
        let html = Data(#"<html><body><p>Bound image</p><img src="images/swatch.png"></body></html>"#.utf8)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let canvas = try XCTUnwrap(CGContext(data: nil, width: 24, height: 12, bitsPerComponent: 8,
            bytesPerRow: 24 * 4, space: space, bitmapInfo: bitmapInfo))
        canvas.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: 24, height: 12))
        let pngBytes = NSMutableData()
        let encoder = try XCTUnwrap(CGImageDestinationCreateWithData(pngBytes, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(encoder, try XCTUnwrap(canvas.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(encoder))
        let png = pngBytes as Data
        let markup = root.appendingPathComponent("bound.html")
        let asset = root.appendingPathComponent("chosen.png")
        let unselectedFolder = root.appendingPathComponent("images", isDirectory: true)
        let unselectedAsset = unselectedFolder.appendingPathComponent("swatch.png")
        try FileManager.default.createDirectory(at: unselectedFolder, withIntermediateDirectories: false)
        try html.write(to: markup, options: .withoutOverwriting)
        try png.write(to: asset, options: .withoutOverwriting)
        try png.write(to: unselectedAsset, options: .withoutOverwriting)
        let source = FileAccessSelection(id: UUID(), selectedURL: markup, role: .sourceRead)
        let image = FileAccessSelection(id: UUID(), selectedURL: asset, role: .sourceRead)
        let url = root.appendingPathComponent("bound.pdf")
        let output = FileAccessSelection(id: UUID(), selectedOutputURL: url)
        let missingBinding = BatchCoordinator.CreateRow(inputID: UUID(),
            input: .selected(.init(selection: source, format: .html)), destination: output)
        let refused = try await coordinator.submitCreate(.init(rows: [missingBinding])) { _, _ in
            XCTFail("Unselected HTML asset reached review")
            return true
        }
        XCTAssertEqual(refused.map(\.outcome), [.failed(.unsupportedContent, committed: [])])
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))

        let selected = BatchCoordinator.CreateRow(inputID: UUID(),
            input: .selected(.init(selection: source, format: .html, htmlImages: ["images/swatch.png": image])),
            destination: output)
        let request = try BatchCoordinator.CreateJob(rows: [selected])
        var reviewedArtifact: WorkerStageReceipt?
        let results = try await coordinator.submitCreate(request) { row, review in
            XCTAssertEqual(row.inputID, selected.inputID)
            XCTAssertEqual(review.destinationID, output.id)
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
            reviewedArtifact = review.candidate.artifact
            return true
        }
        let receipt = try XCTUnwrap(results.first?.committedOutputs.first)
        XCTAssertEqual(results.map(\.outcome), [.completed(.published([receipt]))])
        XCTAssertEqual(receipt.jobID, request.jobID)
        XCTAssertEqual(receipt.inputIDs, [selected.inputID])
        let candidate = try XCTUnwrap(reviewedArtifact)
        XCTAssertEqual(receipt.identity.contentHash, candidate.contentHash)
        XCTAssertEqual(receipt.byteCount, candidate.byteCount)
        try check(receipt, at: url, pages: 1)
        let pdf = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertTrue(pdf.string?.contains("Bound image") == true)
        let page = try XCTUnwrap(pdf.page(at: 0))
        let box = page.bounds(for: .mediaBox)
        let width = Int(box.width.rounded(.up)), height = Int(box.height.rounded(.up))
        let rendering = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: space, bitmapInfo: bitmapInfo))
        rendering.drawPDFPage(try XCTUnwrap(page.pageRef))
        let pixels = try XCTUnwrap(rendering.data).assumingMemoryBound(to: UInt8.self)
        XCTAssertTrue((0..<(width * height)).contains { index in
            let pixel = index * 4
            return pixels[pixel] > 200 && pixels[pixel + 1] < 50 && pixels[pixel + 2] < 50 && pixels[pixel + 3] > 200
        })
        XCTAssertEqual(try Data(contentsOf: markup), html)
        XCTAssertEqual(try Data(contentsOf: asset), png)
        XCTAssertEqual(try Data(contentsOf: unselectedAsset), png)
    }

    func testLinkRemovalRequiresTheCurrentNativeSelectionAndPublishesOnlyTheSelectedDeletion() async throws {
        let fixture = try await pageFixture(sourcePDF: T038TypedURIFixture.ownedUIInput())
        let original = fixture.a
        let revision = try XCTUnwrap(original.currentRevisionID)
        let page = try XCTUnwrap(original.pageIDs.first)
        func links(at point: PDFPoint) async throws -> [ContentElement] {
            guard case .elements(let elements) = try await fixture.reader.editor(session: original.sessionID,
                revision: revision, input: .hit(page: page, point: point, kind: .link), operationID: UUID()) else {
                throw OperationError(code: .verificationFailed)
            }
            return elements
        }
        let selectedLinks = try await links(at: .init(x: 110, y: 610))
        let otherLinks = try await links(at: .init(x: 110, y: 510))
        let selected = try XCTUnwrap(selectedLinks.first?.token)
        let other = try XCTUnwrap(otherLinks.first?.token)
        let id = BatchCoordinator.LinkRemoval.elementID(for: selected)
        XCTAssertNotEqual(id, BatchCoordinator.LinkRemoval.elementID(for: other))
        let operation = BatchOperation.removeSupportedElement(kind: .link, elementID: id)
        let forged = SelectionToken(sessionID: selected.sessionID, revisionID: selected.revisionID,
            pageID: selected.pageID, engineObjectLocator: selected.engineObjectLocator,
            boundingQuads: [T038TypedURIFixture.quad(101, 600)], contentFingerprint: selected.contentFingerprint)
        // Geometry is still independently checked even when the correlation ID matches.
        XCTAssertEqual(BatchCoordinator.LinkRemoval.elementID(for: forged), id)
        let input = try row(original, sequence: 1, name: "removed-link.pdf")
        let output = fixture.output(input.outputName)
        let url = try XCTUnwrap(output.selectedOutputURL)

        for mode in ["missing", "wrong-job", "wrong-row", "wrong-element", "forged-geometry"] {
            let request = try job([input], operation)
            var selections = BatchCoordinator.Selections(outputs: [input.inputID: [output]])
            if mode != "missing" {
                let token = mode == "wrong-element" ? other : (mode == "forged-geometry" ? forged : selected)
                selections.linkRemovals[input.inputID] = .init(jobID: mode == "wrong-job" ? UUID() : request.jobID,
                    inputID: mode == "wrong-row" ? UUID() : input.inputID, token: token)
            }
            let refusal = try await fixture.coordinator.submit(request, selections: selections)
            XCTAssertEqual(refusal.results.first?.outcome, .failed(.revisionConflict, committed: []), mode)
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), mode)
            let current = try await fixture.reader.snapshot(session: original.sessionID)
            XCTAssertEqual(current, original, mode)
        }

        let request = try job([input], operation)
        let result = try await fixture.coordinator.submit(request, selections: .init(outputs: [input.inputID: [output]],
            linkRemovals: [input.inputID: .init(jobID: request.jobID, inputID: input.inputID, token: selected)]))
        XCTAssertEqual(result.aggregate, .success)
        let receipt = try XCTUnwrap(result.committedOutputs.first)
        XCTAssertEqual(result.committedOutputs.count, 1)
        try check(receipt, at: url, pages: 2)
        let saved = try XCTUnwrap(PDFDocument(url: url))
        let first = try XCTUnwrap(saved.page(at: 0))
        XCTAssertEqual(first.annotations.count, 1)
        let retained = try XCTUnwrap(first.annotations.first)
        XCTAssertTrue(retained.bounds.contains(CGPoint(x: 110, y: 510)))
        let destination = try XCTUnwrap(retained.destination ?? (retained.action as? PDFActionGoTo)?.destination)
        XCTAssertTrue(destination.page === saved.page(at: 1))
        let committed = try await fixture.reader.snapshot(session: original.sessionID)
        XCTAssertNotEqual(committed.currentRevisionID, revision)
        let committedBytes = try await fixture.reader.presentationSnapshot(session: committed.sessionID,
            revision: XCTUnwrap(committed.currentRevisionID))
        XCTAssertEqual(receipt.identity.contentHash, committedBytes.contentHash)

        let staleInput = try row(committed, sequence: 1, name: "stale-link.pdf")
        let staleJob = try job([staleInput], operation)
        let staleOutput = fixture.output(staleInput.outputName)
        let stale = try await fixture.coordinator.submit(staleJob, selections: .init(
            outputs: [staleInput.inputID: [staleOutput]],
            linkRemovals: [staleInput.inputID: .init(jobID: staleJob.jobID, inputID: staleInput.inputID, token: selected)]))
        XCTAssertEqual(stale.results.first?.outcome, .failed(.revisionConflict, committed: []))
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(staleOutput.selectedOutputURL).path))
        let afterStale = try await fixture.reader.snapshot(session: committed.sessionID)
        XCTAssertEqual(afterStale, committed)
    }

    func testSingleRasterConversionRequiresExplicitFidelityAcceptance() async throws {
        let fixture = try await pageFixture()
        var controls = ExportControls()
        controls.format = .png
        controls.dpi = "72"
        let input = try row(fixture.a, sequence: 1, name: "single.png", selection: .pages([fixture.a.pageIDs[0]]))
        let output = fixture.output(input.outputName)
        let url = try XCTUnwrap(output.selectedOutputURL)
        let operation = BatchOperation.convert(format: .png)
        var selections = BatchCoordinator.Selections(outputs: [input.inputID: [output]],
            conversionOptions: [input.inputID: try controls.options()])
        let missingReview = try await fixture.coordinator.submit(job([input], operation), selections: selections)
        XCTAssertEqual(missingReview.results.first?.outcome, .failed(.fidelityRequiresReview, committed: []))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))

        var reviews = 0
        for accept in [false, true] {
            selections.reviewSingleConversion = { row, destination, disclosure in
                reviews += 1
                XCTAssertEqual(row, input)
                XCTAssertEqual(destination.id, output.id)
                XCTAssertNil(disclosure.table)
                XCTAssertTrue(disclosure.fidelity.contains { $0.state != .observed })
                XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
                return accept
            }
            let result = try await fixture.coordinator.submit(job([input], operation), selections: selections)
            if accept {
                XCTAssertEqual(result.aggregate, .success)
                let receipt = try XCTUnwrap(result.committedOutputs.first)
                let bytes = try Data(contentsOf: url)
                XCTAssertEqual(receipt.identity.contentHash, FoundationStageHostIO.hash(bytes))
                let source = try XCTUnwrap(CGImageSourceCreateWithData(bytes as CFData, nil))
                let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
                XCTAssertEqual(image.width, 300)
                XCTAssertEqual(image.height, 400)
            } else {
                XCTAssertEqual(result.results.first?.outcome, .failed(.fidelityRequiresReview, committed: []))
                XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
            }
        }
        XCTAssertEqual(reviews, 2)
    }

    func testSingleCSVConfirmsTheNativeTableBeforePublishing() async throws {
        let fixture = try await T101HostedFixture.open(table: true)
        addTeardownBlock {
            do { try await fixture.reader.finish() }
            catch { await fixture.remove(); throw error }
            await fixture.remove()
        }
        let coordinator = try BatchCoordinator(application: .init(service: fixture.reader))
        let page = try XCTUnwrap(fixture.session.pageIDs.first)
        let input = try row(fixture.session, sequence: 1, name: "confirmed.csv", selection: .pages([page]))
        let output = fixture.output(input.outputName)
        let url = try XCTUnwrap(output.selectedOutputURL)
        let operation = BatchOperation.convert(format: .csv)
        var controls = ExportControls()
        controls.format = .csv
        var selections = BatchCoordinator.Selections(outputs: [input.inputID: [output]],
            conversionOptions: [input.inputID: try controls.options()])
        let missing = try await coordinator.submit(job([input], operation), selections: selections)
        XCTAssertEqual(missing.results.first?.outcome, .failed(.fidelityRequiresReview, committed: []))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))

        var reviewedTables = 0
        var reviewedFidelity = 0
        for (acceptTable, acceptFidelity) in [(false, false), (true, false), (true, true)] {
            selections.reviewSingleConversion = { row, destination, disclosure in
                XCTAssertEqual(row, input)
                XCTAssertEqual(destination.id, output.id)
                XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
                if let table = disclosure.table {
                    reviewedTables += 1
                    XCTAssertEqual(table, ["Page 1, table 1", "Item | Value", "Code | 007"])
                    return acceptTable
                }
                reviewedFidelity += 1
                XCTAssertTrue(disclosure.fidelity.contains { $0.state != .observed })
                return acceptFidelity
            }
            let result = try await coordinator.submit(job([input], operation), selections: selections)
            if acceptFidelity {
                XCTAssertEqual(result.aggregate, .success)
                let receipt = try XCTUnwrap(result.committedOutputs.first)
                let bytes = try Data(contentsOf: url)
                XCTAssertEqual(bytes, Data("Item,Value\r\nCode,007\r\n".utf8))
                XCTAssertEqual(receipt.identity.contentHash, FoundationStageHostIO.hash(bytes))
            } else {
                XCTAssertEqual(result.results.first?.outcome, .failed(.fidelityRequiresReview, committed: []))
                XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
            }
        }
        XCTAssertEqual(reviewedTables, 3)
        XCTAssertEqual(reviewedFidelity, 2)
        XCTAssertEqual(try Data(contentsOf: fixture.source), fixture.bytes)

        let staleInput = try row(fixture.session, sequence: 1, name: "stale.csv", selection: .pages([page]))
        let staleOutput = fixture.output(staleInput.outputName)
        let staleURL = try XCTUnwrap(staleOutput.selectedOutputURL)
        let rotate = OperationRequest(operationID: UUID(), sessionID: fixture.session.sessionID,
            expectedRevisionID: fixture.revision, command: .pages(command: .rotate(
                selection: .init(source: input.source, range: .init(pageIDs: [page])), degrees: 90)),
            idempotencyKey: UUID())
        let stale = try await coordinator.submit(job([staleInput], operation), selections: .init(
            outputs: [staleInput.inputID: [staleOutput]], conversionOptions: [staleInput.inputID: try controls.options()],
            reviewSingleConversion: { _, _, disclosure in
                XCTAssertNotNil(disclosure.table)
                let result = try await fixture.reader.pages(rotate)
                if let failure = result.failure { throw failure }
                let changed = try XCTUnwrap(result.session?.currentRevisionID)
                XCTAssertNotEqual(changed, fixture.revision)
                return true
            }))
        XCTAssertEqual(stale.results.first?.outcome, .failed(.revisionConflict, committed: []))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staleURL.path))
        XCTAssertEqual(try Data(contentsOf: fixture.source), fixture.bytes)
    }

    func testHTMLUsesSelectedMarkupAndPublishesVerifiedLocalAssets() async throws {
        let fixture = try await T101HostedFixture.open()
        addTeardownBlock {
            do {
                XCTAssertEqual(try Data(contentsOf: fixture.source), fixture.bytes)
                try await fixture.reader.finish()
            } catch {
                await fixture.remove()
                throw error
            }
            await fixture.remove()
        }
        let coordinator = try BatchCoordinator(application: .init(service: fixture.reader))
        let input = try row(fixture.session, sequence: 1, name: "selected-export.html",
                            selection: .pages([fixture.session.pageIDs[0]]))
        let output = fixture.output(input.outputName)
        let markup = try XCTUnwrap(output.selectedOutputURL)
        let folder = fixture.root.appendingPathComponent("selected-export_files", isDirectory: true)
        let png = folder.appendingPathComponent("page-1.png")
        var controls = ExportControls()
        controls.format = .html
        var selections = BatchCoordinator.Selections(outputs: [input.inputID: [output]],
            conversionOptions: [input.inputID: try controls.options()])
        let operation = BatchOperation.convert(format: .html)

        var reviews = 0
        selections.reviewSingleConversion = { row, destination, disclosure in
            XCTAssertEqual(row, input)
            XCTAssertEqual(destination.id, output.id)
            XCTAssertNil(disclosure.table)
            XCTAssertTrue(disclosure.fidelity.contains { $0.state != .observed })
            XCTAssertFalse(FileManager.default.fileExists(atPath: markup.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
            reviews += 1
            return false
        }
        let declined = try await coordinator.submit(job([input], operation), selections: selections)
        XCTAssertEqual(declined.results.first?.outcome, .failed(.fidelityRequiresReview, committed: []))
        XCTAssertEqual(reviews, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: markup.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let sentinel = Data("existing asset".utf8)
        try sentinel.write(to: png, options: .withoutOverwriting)
        selections.reviewSingleConversion = { _, _, _ in true }
        let blocked = try await coordinator.submit(job([input], operation), selections: selections)
        XCTAssertEqual(blocked.results.first?.outcome, .failed(.nameCollision, committed: []))
        XCTAssertFalse(FileManager.default.fileExists(atPath: markup.path))
        XCTAssertEqual(try Data(contentsOf: png), sentinel)
        try FileManager.default.removeItem(at: folder)

        selections.reviewSingleConversion = { row, destination, disclosure in
            XCTAssertEqual(row, input)
            XCTAssertEqual(destination.id, output.id)
            XCTAssertTrue(disclosure.fidelity.contains { $0.state != .observed })
            XCTAssertFalse(FileManager.default.fileExists(atPath: markup.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
            reviews += 1
            return true
        }
        let request = try job([input], operation)
        let result = try await coordinator.submit(request, selections: selections)
        XCTAssertEqual(result.aggregate, .success, "\(result.results.map(\.outcome))")
        XCTAssertEqual(reviews, 2)
        XCTAssertEqual(result.committedOutputs.map(\.name), [markup.lastPathComponent, png.lastPathComponent])
        let markupReceipt = try XCTUnwrap(result.committedOutputs.first)
        let pngReceipt = try XCTUnwrap(result.committedOutputs.dropFirst().first)
        let htmlBytes = try readBatchArtifact(markupReceipt, job: request, input: input, at: markup)
        let html = try XCTUnwrap(String(data: htmlBytes, encoding: .utf8))
        XCTAssertTrue(html.contains("src=\"selected-export_files/page-1.png\""))
        XCTAssertTrue(html.contains("First"))
        XCTAssertFalse(html.contains("Second"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("page-1.png").path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["page-1.png"])
        let imageBytes = try readBatchArtifact(pngReceipt, job: request, input: input, at: png)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(imageBytes as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(source).map { $0 as String }, "public.png")
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(image.width, 720)
        XCTAssertEqual(image.height, 800)
    }

    func testBatchHTMLCancellationReportsConfirmedInstalledFolderResidue() async throws {
        try await checkBatchHTMLFolderResidue(replaceFolder: false)
    }

    func testBatchHTMLFolderReplacementReportsUncertainResidue() async throws {
        try await checkBatchHTMLFolderResidue(replaceFolder: true)
    }

    #if DEBUG
    func testSessionBatchRefusesRetryWithUncertainHTMLSideEffect() async throws {
        try await checkBatchHTMLFolderResidue(replaceFolder: true, checkContinuation: true)
    }
    #endif

    private func checkBatchHTMLFolderResidue(replaceFolder: Bool, checkContinuation: Bool = false) async throws {
        let observer = BatchHTMLBeforeMarkupObserver()
        let fixture = try await T101HostedFixture.open(ioObserver: observer)
        addTeardownBlock {
            do {
                try await fixture.reader.finish()
            } catch {
                await fixture.remove()
                if replaceFolder, (error as? OperationError)?.code == .recoveryRequired { return }
                throw error
            }
            await fixture.remove()
        }
        let application = ReaderApplicationState(service: fixture.reader)
        let coordinator = try BatchCoordinator(application: application)
        let input = try row(fixture.session, sequence: 1, name: "residue.html",
                            selection: .pages([fixture.session.pageIDs[0]]))
        let output = fixture.output(input.outputName)
        let markup = try XCTUnwrap(output.selectedOutputURL)
        let folder = fixture.root.appendingPathComponent("residue_files", isDirectory: true)
        let displaced = fixture.root.appendingPathComponent("displaced_files", isDirectory: true)
        await observer.arm(folder: folder, displaced: replaceFolder ? displaced : nil)

        var controls = ExportControls()
        controls.format = .html
        let request = try job([input], .convert(format: .html))
        let ledger = try await coordinator.submit(request, selections: .init(
            outputs: [input.inputID: [output]], conversionOptions: [input.inputID: try controls.options()],
            reviewSingleConversion: { _, _, _ in
                XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
                return true
            }))

        let reached = await observer.interrupted
        XCTAssertTrue(reached)
        XCTAssertEqual(ledger.results.count, 1)
        let result = try XCTUnwrap(ledger.results.first)
        XCTAssertEqual(result.outcome, replaceFolder ? .failed(.recoveryRequired, committed: []) : .cancelled(committed: []))
        XCTAssertTrue(result.committedOutputs.isEmpty)
        XCTAssertTrue(ledger.committedOutputs.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: markup.path))
        XCTAssertEqual(try Data(contentsOf: fixture.source), fixture.bytes)
        XCTAssertTrue(fixture.reader.client.foundationDrained)
        XCTAssertEqual(fixture.reader.cleanupUncertain, replaceFolder)
        if replaceFolder {
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: displaced.path), [])
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["sentinel"])
            XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("sentinel")), Data("replacement".utf8))
        } else {
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
        }
        XCTAssertEqual(result.htmlFolderResidue, .init(name: folder.lastPathComponent,
            disposition: replaceFolder ? .possiblyRetained : .confirmedInstalled))
        #if DEBUG
        if checkContinuation {
            try await assertContinuationRefused(.recoveryRequired, by: coordinator, job: request,
                input: input, destination: fixture.output("retry.html"))
            XCTAssertEqual(application.batchResults(jobID: request.jobID), ledger.results)
            XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("sentinel")), Data("replacement".utf8))
            XCTAssertFalse(FileManager.default.fileExists(
                atPath: fixture.root.appendingPathComponent("retry_files").path))
        }
        #endif
    }

    func testHTMLPreservesMarkupReceiptOnLateAssetCollision() async throws {
        let observer = BatchLateCollisionObserver()
        let fixture = try await T101HostedFixture.open(ioObserver: observer)
        addTeardownBlock {
            do {
                XCTAssertEqual(try Data(contentsOf: fixture.source), fixture.bytes)
                try await fixture.reader.finish()
            } catch {
                await fixture.remove()
                throw error
            }
            await fixture.remove()
        }
        let coordinator = try BatchCoordinator(application: .init(service: fixture.reader))
        let input = try row(fixture.session, sequence: 1, name: "late.html",
                            selection: .pages(fixture.session.pageIDs))
        let output = fixture.output(input.outputName)
        let markup = try XCTUnwrap(output.selectedOutputURL)
        let folder = fixture.root.appendingPathComponent("late_files", isDirectory: true)
        let occupied = folder.appendingPathComponent("page-1.png")
        let suffix = folder.appendingPathComponent("page-2.png")
        let sentinel = Data("Existing asset".utf8)
        await observer.arm(destination: occupied, contents: sentinel)
        var controls = ExportControls()
        controls.format = .html
        let request = try job([input], .convert(format: .html))
        let ledger = try await coordinator.submit(request, selections: .init(
            outputs: [input.inputID: [output]], conversionOptions: [input.inputID: try controls.options()],
            reviewSingleConversion: { _, _, _ in
                XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
                return true
            }))
        XCTAssertEqual(ledger.aggregate, .partial, "\(ledger.results.map(\.outcome))")
        let receipt = try XCTUnwrap(ledger.committedOutputs.first)
        XCTAssertEqual(ledger.results.first?.outcome, .failed(.nameCollision, committed: [receipt]))
        let bytes = try readBatchArtifact(receipt, job: request, input: input, at: markup)
        XCTAssertTrue(String(decoding: bytes, as: UTF8.self).contains("src=\"late_files/page-1.png\""))
        XCTAssertTrue(String(decoding: bytes, as: UTF8.self).contains("src=\"late_files/page-2.png\""))
        XCTAssertEqual(try Data(contentsOf: occupied), sentinel)
        XCTAssertFalse(FileManager.default.fileExists(atPath: suffix.path))
    }

    func testMultiTableCSVPreservesFirstReceiptOnLateSecondCollision() async throws {
        try await checkMultiTableCSVLateCollision(checkContinuation: false)
    }

    #if DEBUG
    func testSessionBatchRefusesRetryOfVerifiedCSVPrefix() async throws {
        try await checkMultiTableCSVLateCollision(checkContinuation: true)
    }
    #endif

    private func checkMultiTableCSVLateCollision(checkContinuation: Bool) async throws {
        let observer = BatchLateCollisionObserver()
        let fixture = try await pageFixture(observer: observer, sourcePDF: twoUnruledTablesPDF())
        let input = try row(fixture.a, sequence: 1, name: "late.csv",
                            selection: .pages([fixture.a.pageIDs[1], fixture.a.pageIDs[0]]))
        let outputs = [fixture.output("late-1.csv"), fixture.output("late-2.csv")]
        let first = try XCTUnwrap(outputs[0].selectedOutputURL)
        let second = try XCTUnwrap(outputs[1].selectedOutputURL)
        let sentinel = Data("Existing table".utf8)
        await observer.arm(destination: second, contents: sentinel)
        var controls = ExportControls()
        controls.format = .csv
        let request = try job([input], .convert(format: .csv))
        let ledger = try await fixture.coordinator.submit(request, selections: .init(
            outputs: [input.inputID: outputs], conversionOptions: [input.inputID: try controls.options()],
            reviewSingleConversion: { _, _, _ in
                XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
                XCTAssertFalse(FileManager.default.fileExists(atPath: second.path))
                return true
            }))
        let receipt = try XCTUnwrap(ledger.committedOutputs.first)
        XCTAssertEqual(ledger.aggregate, .partial)
        XCTAssertEqual(ledger.results.first?.outcome, .failed(.nameCollision, committed: [receipt]))
        XCTAssertEqual(try readBatchArtifact(receipt, job: request, input: input, at: first),
                       Data("Part,Units\r\nNut,018\r\n".utf8))
        XCTAssertEqual(try Data(contentsOf: second), sentinel)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent(input.outputName).path))
        #if DEBUG
        if checkContinuation {
            let newOutput = fixture.output("retry.csv")
            try await assertContinuationRefused(.revisionConflict, by: fixture.coordinator,
                job: request, input: input, destination: newOutput)
            XCTAssertEqual(fixture.application.batchResults(jobID: request.jobID), ledger.results)
            XCTAssertEqual(try readBatchArtifact(receipt, job: request, input: input, at: first),
                           Data("Part,Units\r\nNut,018\r\n".utf8))
            XCTAssertEqual(try Data(contentsOf: second), sentinel)
        }
        #endif
    }

    #if DEBUG
    func testSessionBatchRetriesKnownPreflightCollisionWithFreshCopy() async throws {
        let fixture = try await pageFixture()
        let input = try row(fixture.a, sequence: 1, name: "occupied.pdf",
                            selection: .ranges([[fixture.a.pageIDs[0]]]))
        let originalJob = try job([input], .split())
        let occupied = fixture.output(input.outputName)
        let occupiedURL = try XCTUnwrap(occupied.selectedOutputURL)
        let sentinel = Data("Already here".utf8)
        try sentinel.write(to: occupiedURL, options: .withoutOverwriting)
        let before = try fixture.reader.client.qualificationSnapshot().submittedJobs
        let original = try await fixture.coordinator.submit(originalJob,
            selections: .init(outputs: [input.inputID: [occupied]]))
        XCTAssertEqual(original.results.map(\.outcome), [.failed(.nameCollision, committed: [])])
        XCTAssertEqual(try fixture.reader.client.qualificationSnapshot().submittedJobs, before)

        let newJobID = UUID(), newInputID = UUID(), newKey = UUID()
        let output = fixture.output("retry.pdf")
        let retry = try await fixture.coordinator.continueBatch(jobID: originalJob.jobID, inputID: input.inputID,
            newJobID: newJobID, newInputID: newInputID, idempotencyKey: newKey, destination: output)
        XCTAssertEqual(retry.job.jobID, newJobID)
        XCTAssertEqual(retry.job.request.idempotencyKey, newKey)
        let resumed = try XCTUnwrap(retry.job.inputs.first)
        XCTAssertEqual(resumed.inputID, newInputID)
        XCTAssertEqual(resumed.source, input.source)
        XCTAssertEqual(resumed.selection, input.selection)
        XCTAssertEqual(retry.aggregate, .success)
        try checkBatchPDF(XCTUnwrap(retry.committedOutputs.first), job: retry.job,
                          input: resumed, output: output, labels: [T048SyntheticPDF.a1.label])
        try await assertContinuationRefused(.revisionConflict, by: fixture.coordinator,
            job: retry.job, input: resumed, destination: fixture.output("already-published.pdf"))
        XCTAssertEqual(fixture.application.batchResults(jobID: originalJob.jobID), original.results)
        XCTAssertEqual(try Data(contentsOf: occupiedURL), sentinel)
    }
    #endif

    func testMultiTableCSVRequiresExactNumberedSelectionsAndConsent() async throws {
        let fixture = try await pageFixture(sourcePDF: twoUnruledTablesPDF())
        let input = try row(fixture.a, sequence: 1, name: "tables.csv",
                            selection: .pages([fixture.a.pageIDs[1], fixture.a.pageIDs[0]]))
        let base = fixture.output(input.outputName)
        let outputs = [fixture.output("tables-1.csv"), fixture.output("tables-2.csv")]
        let urls = try outputs.map { try XCTUnwrap($0.selectedOutputURL) }
        let baseURL = try XCTUnwrap(base.selectedOutputURL)
        let operation = BatchOperation.convert(format: .csv)
        var controls = ExportControls()
        controls.format = .csv
        let options = try controls.options()
        let expectedTables = ["Page 2, table 1", "Part | Units", "Nut | 018",
                              "Page 1, table 2", "Item | Value", "Code | 007"]
        var tableReviews = 0
        var fidelityReviews = 0
        for (acceptTable, acceptFidelity) in [(false, false), (true, false), (true, true)] {
            let request = try job([input], operation)
            let selections = BatchCoordinator.Selections(outputs: [input.inputID: outputs],
                conversionOptions: [input.inputID: options], reviewSingleConversion: { row, destination, disclosure in
                    XCTAssertEqual(row, input)
                    XCTAssertEqual(destination.id, outputs[0].id)
                    XCTAssertTrue((urls + [baseURL]).allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
                    if let table = disclosure.table {
                        tableReviews += 1
                        XCTAssertEqual(table, expectedTables)
                        return acceptTable
                    }
                    fidelityReviews += 1
                    XCTAssertTrue(disclosure.fidelity.contains { $0.state != .observed })
                    return acceptFidelity
                })
            let result = try await fixture.coordinator.submit(request, selections: selections)
            if !acceptFidelity {
                XCTAssertEqual(result.results.first?.outcome, .failed(.fidelityRequiresReview, committed: []))
                XCTAssertTrue((urls + [baseURL]).allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
                continue
            }
            XCTAssertEqual(result.aggregate, .success, "\(result.results.map(\.outcome))")
            XCTAssertEqual(tableReviews, 3)
            XCTAssertEqual(fidelityReviews, 2)
            XCTAssertEqual(result.committedOutputs.map(\.name), urls.map(\.lastPathComponent))
            let first = try XCTUnwrap(result.committedOutputs.first)
            let second = try XCTUnwrap(result.committedOutputs.dropFirst().first)
            XCTAssertEqual(try readBatchArtifact(first, job: request, input: input, at: urls[0]),
                           Data("Part,Units\r\nNut,018\r\n".utf8))
            XCTAssertEqual(try readBatchArtifact(second, job: request, input: input, at: urls[1]),
                           Data("Item,Value\r\nCode,007\r\n".utf8))
            XCTAssertFalse(FileManager.default.fileExists(atPath: baseURL.path))
        }

        let incomplete = fixture.output("incomplete-1.csv")
        let incompleteRow = try row(fixture.a, sequence: 1, name: "incomplete.csv", selection: input.selection)
        let incompleteURL = try XCTUnwrap(incomplete.selectedOutputURL)
        let inferredURL = fixture.root.appendingPathComponent("incomplete-2.csv")
        let refused = try await fixture.coordinator.submit(job([incompleteRow], operation), selections: .init(
            outputs: [incompleteRow.inputID: [incomplete]], conversionOptions: [incompleteRow.inputID: options],
            reviewSingleConversion: { _, _, _ in true }))
        XCTAssertEqual(refused.aggregate, .failure)
        XCTAssertTrue(refused.committedOutputs.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: incompleteURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: inferredURL.path))
    }

    func testSeparateRasterConversionReviewsOrderedSelectedLeavesAndPublishesRealReceipts() async throws {
        let fixture = try await pageFixture()
        for format in [ConversionFormat.png, .jpeg, .gif, .tiff] {
            var controls = ExportControls()
            controls.format = format
            controls.dpi = "72"
            let input = try row(fixture.a, sequence: 1, name: "images.\(controls.fileExtension)",
                                selection: .pages([fixture.a.pageIDs[1], fixture.a.pageIDs[0]]))
            let outputs = (1...2).map { fixture.output("images-\($0).\(controls.fileExtension)") }
            let urls = try outputs.map { try XCTUnwrap($0.selectedOutputURL) }
            let operation = BatchOperation.convert(format: format)
            var selections = BatchCoordinator.Selections(outputs: [input.inputID: [outputs[0]]],
                conversionOptions: [input.inputID: try controls.options()])
            let missingLeaf = try await fixture.coordinator.submit(job([input], operation), selections: selections)
            XCTAssertEqual(missingLeaf.results.first?.outcome, .failed(.permissionDenied, committed: []))
            selections.outputs[input.inputID] = outputs
            let noReview = try await fixture.coordinator.submit(job([input], operation), selections: selections)
            XCTAssertEqual(noReview.results.first?.outcome, .failed(.fidelityRequiresReview, committed: []))
            XCTAssertTrue(urls.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })

            var reviewed = false
            selections.reviewRasterConversion = { row, destinations, reports in
                XCTAssertEqual(row, input)
                XCTAssertEqual(destinations.map(\.id), outputs.map(\.id))
                XCTAssertTrue(reports.contains { $0.state != .observed })
                XCTAssertTrue(urls.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
                reviewed = true
                return true
            }
            let result = try await fixture.coordinator.submit(job([input], operation), selections: selections)
            XCTAssertTrue(reviewed)
            XCTAssertEqual(result.aggregate, .success)
            XCTAssertEqual(result.committedOutputs.map(\.name), urls.map(\.lastPathComponent))
            for (index, receipt) in result.committedOutputs.enumerated() {
                let bytes = try Data(contentsOf: urls[index])
                XCTAssertEqual(receipt.identity.contentHash, FoundationStageHostIO.hash(bytes))
                XCTAssertEqual(receipt.byteCount, Int64(bytes.count))
                let source = try XCTUnwrap(CGImageSourceCreateWithData(bytes as CFData, nil))
                XCTAssertEqual(CGImageSourceGetCount(source), 1)
                let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
                XCTAssertEqual(image.width, [370, 300][index])
                XCTAssertEqual(image.height, [290, 400][index])
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent(input.outputName).path))
        }
    }

    func testBatchReceiptRetainsPublishedIdentityAfterIdenticalLeafReplacement() async throws {
        let fixture = try await pageFixture()
        let input = try row(fixture.a, sequence: 1, name: "exact-receipt.pdf")
        let job = try job([input], .compress(.lossless))
        let output = fixture.output(input.outputName)
        let url = try XCTUnwrap(output.selectedOutputURL)
        let (source, fingerprint) = try await fixture.reader.selectedSource(fixture.a, operationID: job.jobID)
        let bytes = try Data(contentsOf: XCTUnwrap(source.selectedURL))
        let stage = try await fixture.reader.stageT101Artifact(bytes, hash: fingerprint.sha256)
        addTeardownBlock {
            let clean = await fixture.reader.cleanupT101Stage(stage)
            XCTAssertTrue(clean)
        }
        let id = UUID()
        let receipt = try await fixture.reader.exporter.publish(.init(transactionID: id, source: source,
            expectedSource: fingerprint, destination: output,
            artifact: .init(url: stage.url, sha256: fingerprint.sha256, byteCount: Int64(bytes.count), verificationID: id),
            intent: .newCopy))
        let retained = fixture.root.appendingPathComponent("original-published-inode.pdf")
        try FileManager.default.moveItem(at: url, to: retained)
        try bytes.write(to: url, options: .withoutOverwriting)
        var published = stat(), replacement = stat()
        XCTAssertEqual(lstat(retained.path, &published), 0)
        XCTAssertEqual(lstat(url.path, &replacement), 0)
        XCTAssertNotEqual(FoundationStageHostIO.identity(published), FoundationStageHostIO.identity(replacement))
        var attempt = BatchCoordinator.Attempt()
        XCTAssertThrowsError(try fixture.coordinator.append(receipt,
            selected: .init(id: UUID(), selectedOutputURL: url), expectedID: id, job: job, inputs: [input], into: &attempt)) {
            XCTAssertEqual(($0 as? OperationError)?.code, .recoveryRequired)
        }
        try fixture.coordinator.append(receipt, selected: output, expectedID: id, job: job, inputs: [input], into: &attempt)
        let actual = try XCTUnwrap(attempt.outputs.first)
        XCTAssertEqual(actual.identity.resourceIdentifier, FoundationStageHostIO.identity(published))
        XCTAssertNotEqual(actual.identity.resourceIdentifier, FoundationStageHostIO.identity(replacement))
    }

    #if DEBUG
    func testSeparateRasterConversionPreservesFirstReceiptOnLateSecondCollision() async throws {
        let arrived = expectation(description: "First raster copy reached durable publication")
        let gate = BatchPublicationGate(arrived)
        let fixture = try await pageFixture(observer: gate)
        let input = try row(fixture.a, sequence: 1, name: "raster.png",
                            selection: .pages(Array(fixture.a.pageIDs.prefix(2))))
        var controls = ExportControls()
        controls.format = .png
        controls.dpi = "72"
        let outputs = [fixture.output("raster-1.png"), fixture.output("raster-2.png")]
        let firstURL = try XCTUnwrap(outputs[0].selectedOutputURL)
        let secondURL = try XCTUnwrap(outputs[1].selectedOutputURL)
        let job = try job([input], .convert(format: .png))
        let selections = BatchCoordinator.Selections(outputs: [input.inputID: outputs],
            conversionOptions: [input.inputID: try controls.options()], reviewRasterConversion: { _, _, _ in true })
        let work = Task { try await fixture.coordinator.submit(job, selections: selections) }
        await fulfillment(of: [arrived], timeout: 25)
        let collision = Data("occupied".utf8)
        do { try collision.write(to: secondURL, options: .withoutOverwriting) }
        catch {
            await gate.release()
            _ = try? await work.value
            throw error
        }
        await gate.release()
        let ledger = try await work.value
        let receipt = try XCTUnwrap(ledger.committedOutputs.first)
        XCTAssertEqual(ledger.aggregate, .partial)
        XCTAssertEqual(ledger.results.first?.outcome, .failed(.nameCollision, committed: [receipt]))
        XCTAssertEqual(ledger.committedOutputs.map(\.name), [firstURL.lastPathComponent])
        XCTAssertEqual(receipt.identity.contentHash, FoundationStageHostIO.hash(try Data(contentsOf: firstURL)))
        XCTAssertEqual(try Data(contentsOf: secondURL), collision)
    }

    func testSplitViewModelTracksActiveRowAndCancelsWithoutDispatchingSuffix() async throws {
        let firstArrived = XCTestExpectation(description: "First Split is awaiting destination readback")
        let secondArrived = XCTestExpectation(description: "Second Split is awaiting destination readback")
        let finished = XCTestExpectation(description: "The view model finishes the submission")
        let gate = BatchPublicationGate(firstArrived)
        let fixture = try await pageFixture(observer: gate)
        let suffix = try await openBatchPageSource([T048SyntheticPDF.a3], named: "c.pdf", in: fixture)
        let documents = [fixture.a, fixture.b, suffix]
        let originals = try ["a.pdf", "b.pdf", "c.pdf"].map { name in
            let url = fixture.root.appendingPathComponent(name)
            return (url, try Data(contentsOf: url))
        }
        let outputs = ["first.pdf", "second.pdf", "third.pdf"].map { fixture.output($0) }
        let urls = try outputs.map { try XCTUnwrap($0.selectedOutputURL) }
        let inputs = try zip(documents, outputs).enumerated().map { index, pair in
            let (document, output) = pair
            var input = BatchViewModel.Input(name: originals[index].0.lastPathComponent,
                source: try binding(document), pages: document.pageIDs)
            input.destination = output
            return input
        }
        let window = ReaderWindowState(application: fixture.application)
        let native = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        native.isReleasedWhenClosed = false
        window.nativeWindow = native
        native.orderFront(nil)
        defer { native.orderOut(nil) }

        let model = BatchViewModel(inputs: inputs, operation: .split)
        let client = fixture.reader.client
        let before = try client.qualificationSnapshot().submittedJobs
        XCTAssertNil(model.activeInputID)
        XCTAssertTrue(model.canStart)
        XCTAssertTrue(window.canUseBatchPanels)
        model.start(in: window)
        guard model.running else {
            return XCTFail("Split submission did not start")
        }
        withObservationTracking {
            _ = model.running
        } onChange: {
            finished.fulfill()
        }

        await fulfillment(of: [firstArrived], timeout: 25)
        var firstBytes: Data?
        var secondBytes: Data?
        if await gate.isHolding {
            XCTAssertTrue(model.running)
            XCTAssertNil(model.ledger)
            XCTAssertEqual(model.activeInputID, inputs[0].id)
            XCTAssertEqual(try? client.qualificationSnapshot().submittedJobs, before + 2)
            firstBytes = try? Data(contentsOf: urls[0])
            XCTAssertNotNil(firstBytes)
            XCTAssertFalse(FileManager.default.fileExists(atPath: urls[1].path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: urls[2].path))
            await gate.advance(to: secondArrived)

            await fulfillment(of: [secondArrived], timeout: 25)
            if await gate.isHolding {
                XCTAssertTrue(model.running)
                XCTAssertNil(model.ledger)
                XCTAssertEqual(model.activeInputID, inputs[1].id)
                XCTAssertEqual(try? client.qualificationSnapshot().submittedJobs, before + 4)
                XCTAssertEqual(try? Data(contentsOf: urls[0]), firstBytes)
                secondBytes = try? Data(contentsOf: urls[1])
                XCTAssertNotNil(secondBytes)
                XCTAssertFalse(FileManager.default.fileExists(atPath: urls[2].path))
                model.cancel()
                XCTAssertTrue(model.cancelling)
                XCTAssertTrue(model.running)
                XCTAssertEqual(model.activeInputID, inputs[1].id)
            }
        }
        await gate.release()
        await fulfillment(of: [finished], timeout: 25)

        XCTAssertFalse(model.running)
        XCTAssertFalse(model.cancelling)
        XCTAssertNil(model.activeInputID)
        XCTAssertNil(model.error)
        for (url, original) in originals {
            XCTAssertEqual(try Data(contentsOf: url), original)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: urls[2].path))
        XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, before + 4)
        let ledger = try XCTUnwrap(model.ledger)
        XCTAssertEqual(ledger.aggregate, .cancelled)
        XCTAssertEqual(ledger.results.map(\.inputID), inputs.map(\.id))
        guard ledger.results.count == inputs.count else { return }
        XCTAssertEqual(ledger.results[2].outcome, .skipped(.cancelled, disposition: .notStarted))
        XCTAssertEqual(ledger.committedOutputs.count, 2)
        let firstReceipt = try XCTUnwrap(ledger.results[0].committedOutputs.first)
        let secondReceipt = try XCTUnwrap(ledger.results[1].committedOutputs.first)
        XCTAssertEqual(ledger.results[0].outcome, .completed(.published([firstReceipt])))
        let secondOutcome = ledger.results[1].outcome
        XCTAssertTrue(secondOutcome == .completed(.published([secondReceipt]))
                      || secondOutcome == .cancelled(committed: [secondReceipt]))
        try checkBatchPDF(firstReceipt, job: ledger.job, input: ledger.job.inputs[0],
                          output: outputs[0], labels: [T048SyntheticPDF.a1.label])
        try checkBatchPDF(secondReceipt, job: ledger.job, input: ledger.job.inputs[1],
                          output: outputs[1], labels: [T048SyntheticPDF.b1.label])
        XCTAssertEqual(try Data(contentsOf: urls[0]), try XCTUnwrap(firstBytes))
        XCTAssertEqual(try Data(contentsOf: urls[1]), try XCTUnwrap(secondBytes))
        XCTAssertEqual(fixture.application.batchResults(jobID: ledger.job.jobID), ledger.results)
    }

    func testSerialCancellationAndNoReplayAtDurablePublicationBoundary() async throws {
        let arrived = expectation(description: "First real copy crossed atomic publication")
        let gate = BatchPublicationGate(arrived)
        let fixture = try await pageFixture(observer: gate)
        let first = try row(fixture.a, sequence: 1, name: "first.pdf", selection: .ranges([[fixture.a.pageIDs[0]]]))
        let second = try row(fixture.b, sequence: 2, name: "second.pdf", selection: .ranges([[fixture.b.pageIDs[0]]]))
        let job = try self.job([first, second], .split())
        let firstOutput = fixture.output(first.outputName), secondOutput = fixture.output(second.outputName)
        let selections = BatchCoordinator.Selections(outputs: [first.inputID: [firstOutput], second.inputID: [secondOutput]])
        let client = fixture.reader.client
        let before = try client.qualificationSnapshot().submittedJobs
        let work = Task { try await fixture.coordinator.submit(job, selections: selections) }

        await fulfillment(of: [arrived], timeout: 25)
        // One split involves the transform and independent native inspection.
        let held = try? client.qualificationSnapshot().submittedJobs
        XCTAssertEqual(held, before + 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("second.pdf").path))
        do {
            _ = try await fixture.coordinator.submit(job, selections: selections)
            XCTFail("An overlapping submission entered while the copy was being verified")
        } catch { XCTAssertEqual((error as? OperationError)?.code, .resourceLimit) }
        work.cancel()
        await gate.release()
        let ledger = try await work.value

        XCTAssertEqual(ledger.aggregate, .cancelled)
        XCTAssertEqual(ledger.results[1].outcome, .skipped(.cancelled, disposition: .notStarted))
        let receipt = try XCTUnwrap(ledger.committedOutputs.first)
        let url = try XCTUnwrap(firstOutput.selectedOutputURL)
        try check(receipt, at: url, pages: 1)
        let data = try Data(contentsOf: url)

        let replaySelections = BatchCoordinator.Selections(outputs: [
            first.inputID: [fixture.output(first.outputName)], second.inputID: [fixture.output(second.outputName)]
        ])
        do {
            _ = try await fixture.coordinator.submit(job, selections: replaySelections)
            XCTFail("A terminal job was replayed")
        } catch { XCTAssertEqual((error as? OperationError)?.code, .revisionConflict) }
        XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, held)
        XCTAssertEqual(try Data(contentsOf: url), data)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("second.pdf").path))
    }

    func testBatchCreateCancellationSharesAdmissionAndReplayWithGenericBatch() async throws {
        try await checkBatchCreateCancellation(checkLookup: false)
    }

    func testSessionBatchLooksUpTypedCreateWithOriginalReceipts() async throws {
        try await checkBatchCreateCancellation(checkLookup: true)
    }

    private func checkBatchCreateCancellation(checkLookup: Bool) async throws {
        let arrived = expectation(description: "First Create copy crossed atomic publication")
        let gate = BatchPublicationGate(arrived)
        let fixture = try await pageFixture(observer: gate)
        let genericInput = try row(fixture.a, sequence: 1, name: "generic.pdf",
                                   selection: .ranges([[fixture.a.pageIDs[0]]]))
        let generic = try job([genericInput], .split())
        let selections = BatchCoordinator.Selections(outputs: [genericInput.inputID: [fixture.output(genericInput.outputName)]])
        let rows = ["created.pdf", "unstarted.pdf"].map { name in
            BatchCoordinator.CreateRow(inputID: UUID(), input: .blank(width: 144, height: 216),
                destination: fixture.output(name))
        }
        let create = try BatchCoordinator.CreateJob(idempotencyKey: generic.request.idempotencyKey, rows: rows)
        let client = fixture.reader.client
        let before = try client.qualificationSnapshot().submittedJobs
        let work = Task {
            try await fixture.coordinator.submitCreate(create) { row, _ in
                XCTAssertEqual(row.inputID, rows[0].inputID)
                return true
            }
        }

        await fulfillment(of: [arrived], timeout: 25)
        let held = try? client.qualificationSnapshot().submittedJobs
        XCTAssertEqual(held, before + 1)
        do {
            _ = try await fixture.coordinator.submit(generic, selections: selections)
            XCTFail("Generic submission entered during Create publication")
        } catch { XCTAssertEqual((error as? OperationError)?.code, .resourceLimit) }
        work.cancel()
        await gate.release()
        let results = try await work.value
        let receipt = try XCTUnwrap(results.first?.committedOutputs.first)
        XCTAssertEqual(results.map(\.outcome), [.completed(.published([receipt])),
            .skipped(.cancelled, disposition: .notStarted)])
        let first = try XCTUnwrap(rows[0].destination.selectedOutputURL)
        try check(receipt, at: first, pages: 1)
        let original = try Data(contentsOf: first)

        do {
            _ = try await fixture.coordinator.submit(generic, selections: selections)
            XCTFail("Generic submission reused the cancelled Create job's key")
        } catch { XCTAssertEqual((error as? OperationError)?.code, .revisionConflict) }
        do {
            _ = try await fixture.coordinator.submitCreate(create) { _, _ in
                XCTFail("Replayed Create reached review")
                return true
            }
            XCTFail("Cancelled Create job was replayed")
        } catch { XCTAssertEqual((error as? OperationError)?.code, .revisionConflict) }
        XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, held)
        XCTAssertEqual(try Data(contentsOf: first), original)
        for name in ["unstarted.pdf", genericInput.outputName] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent(name).path))
        }
        if checkLookup {
            let stored = try XCTUnwrap(fixture.application.batchResults(jobID: create.jobID))
            XCTAssertEqual(stored, results)
            XCTAssertEqual(stored.first?.committedOutputs, [receipt])
            let foreign = ReaderApplicationState(service: fixture.reader)
            XCTAssertNil(foreign.batchResults(jobID: create.jobID))
        }
    }

    func testStoppedWorkerFailsCurrentRowAndSkipsRemainingWithoutReplay() async throws {
        try await checkStoppedWorker(checkContinuation: false)
    }

    func testSessionBatchContinuationRequiresExplicitWorkerRecovery() async throws {
        try await checkStoppedWorker(checkContinuation: true)
    }

    private func checkStoppedWorker(checkContinuation: Bool) async throws {
        let arrived = expectation(description: "First split reached durable publication")
        let gate = BatchPublicationGate(arrived)
        let fixture = try await pageFixture(observer: gate, expectRecoveryOnFinish: true)
        let third = fixture.root.appendingPathComponent("third.pdf")
        try T048SyntheticPDF.pdf(T048SyntheticPDF.a).write(to: third, options: .withoutOverwriting)
        let another = try await fixture.reader.open(.init(id: UUID(), selectedURL: third, role: .sourceRead))
        let rows = try [fixture.a, fixture.b, another].enumerated().map { index, document in
            try row(document, sequence: index + 1, name: "part-\(index + 1).pdf",
                    selection: .ranges([[document.pageIDs[0]]]))
        }
        let job = try self.job(rows, .split())
        let selections = BatchCoordinator.Selections(outputs: Dictionary(uniqueKeysWithValues: rows.map {
            ($0.inputID, [fixture.output($0.outputName)])
        }))
        let client = fixture.reader.client
        let work = Task { try await fixture.coordinator.submit(job, selections: selections) }
        await fulfillment(of: [arrived], timeout: 25)
        let submitted = try? client.qualificationSnapshot().submittedJobs
        // Retire the actual reader facade after its first signed operation.
        // Its next real submission refuses with workerCrashed before transfer.
        client.close()
        await gate.release()

        let ledger = try await work.value
        XCTAssertEqual(ledger.aggregate, .partial)
        XCTAssertEqual(ledger.results[1].outcome, .failed(.workerCrashed, committed: []))
        XCTAssertEqual(ledger.results[2].outcome, .skipped(.recoveryRequired, disposition: .notStarted))
        let receipt = try XCTUnwrap(ledger.committedOutputs.first)
        XCTAssertEqual(ledger.committedOutputs.count, 1)
        try check(receipt, at: fixture.root.appendingPathComponent(rows[0].outputName), pages: 1)
        XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, submitted)
        XCTAssertEqual(client.recoveryQueryCountForQualification(), 0)
        for row in rows.dropFirst() {
            XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent(row.outputName).path))
        }
        do {
            _ = try await fixture.coordinator.submit(job, selections: selections)
            XCTFail("A new submission entered before explicit recovery")
        } catch { XCTAssertEqual((error as? OperationError)?.code, .recoveryRequired) }
        if checkContinuation {
            try await assertContinuationRefused(.recoveryRequired, by: fixture.coordinator, job: job,
                input: rows[2], destination: fixture.output("blocked.pdf"))
            XCTAssertEqual(client.recoveryQueryCountForQualification(), 0)
            XCTAssertEqual(fixture.application.batchResults(jobID: job.jobID), ledger.results)
        }
    }

    func testSessionBatchRejectsOversizedDestinationsWithoutReservingIDs() async throws {
        let fixture = try await pageFixture()
        let input = try row(fixture.a, sequence: 1, name: "bounded.pdf",
                            selection: .ranges([[fixture.a.pageIDs[0]]]))
        let request = try job([input], .split())
        let valid = fixture.output(input.outputName)
        let excess = (0...PageOperationLimits.maximumPages).map { fixture.output("excess-\($0).pdf") }
        let submitted = try fixture.reader.client.qualificationSnapshot().submittedJobs
        do {
            _ = try await fixture.coordinator.submit(request, selections: .init(outputs: [input.inputID: excess]))
            XCTFail("Oversized selection must fail before admission")
        } catch { XCTAssertEqual((error as? OperationError)?.code, .resourceLimit) }
        XCTAssertEqual(try fixture.reader.client.qualificationSnapshot().submittedJobs, submitted)
        XCTAssertNil(fixture.application.batchResults(jobID: request.jobID))
        XCTAssertFalse(fixture.application.hasBatchDestination(excess[0].id))
        XCTAssertFalse(fixture.application.hasBatchInput(input.inputID))
        let corrected = try await fixture.coordinator.submit(request,
            selections: .init(outputs: [input.inputID: [valid]]))
        XCTAssertEqual(corrected.aggregate, .success)
        let receipt = try XCTUnwrap(corrected.committedOutputs.first)
        try checkBatchPDF(receipt, job: request, input: input, output: valid, labels: [T048SyntheticPDF.a1.label])
    }

    func testSessionBatchDestinationBudgetDoesNotEvictOrPartiallyReserve() throws {
        let application = ReaderApplicationState(service: try XCTUnwrap(ReaderApplicationState().service))
        let accepted = (0..<65_536).map { _ in UUID() }
        try application.reserveBatch(jobID: UUID(), idempotencyKey: UUID(), inputIDs: [], destinationIDs: accepted)
        let jobID = UUID(), key = UUID(), inputID = UUID(), newDestination = UUID()
        XCTAssertThrowsError(try application.reserveBatch(jobID: jobID, idempotencyKey: key,
            inputIDs: [inputID], destinationIDs: [accepted[0], newDestination])) {
            XCTAssertEqual(($0 as? OperationError)?.code, .resourceLimit)
        }
        XCTAssertTrue(application.hasBatchDestination(accepted[0]))
        XCTAssertTrue(application.hasBatchDestination(try XCTUnwrap(accepted.last)))
        XCTAssertFalse(application.hasBatchDestination(newDestination))
        XCTAssertFalse(application.hasBatchInput(inputID))
        try application.reserveBatch(jobID: jobID, idempotencyKey: key,
            inputIDs: [inputID], destinationIDs: [accepted[0]])
        XCTAssertTrue(application.hasBatchInput(inputID))
    }

    func testSessionBatchRejectsOldSaveAsFromUnstartedMultiOutputRow() async throws {
        let arrived = expectation(description: "First split reached durable publication")
        let gate = BatchPublicationGate(arrived)
        let fixture = try await pageFixture(observer: gate)
        let third = try await openBatchPageSource(T048SyntheticPDF.a, named: "third-source.pdf", in: fixture)
        let first = try row(fixture.a, sequence: 1, name: "first.pdf", selection: .ranges([[fixture.a.pageIDs[0]]]))
        let pending = try row(fixture.b, sequence: 2, name: "pending.pdf", selection: .ranges([[fixture.b.pageIDs[0]]]))
        let multiple = try row(third, sequence: 3, name: "multiple.pdf",
                               selection: .ranges([[third.pageIDs[0]], [third.pageIDs[1]]]))
        let original = try job([first, pending, multiple], .split())
        let firstOutput = fixture.output(first.outputName)
        let oldOutputs = [fixture.output("multiple-1.pdf"), fixture.output("multiple-2.pdf")]
        let selections = BatchCoordinator.Selections(outputs: [first.inputID: [firstOutput],
            pending.inputID: [fixture.output(pending.outputName)], multiple.inputID: oldOutputs])
        let work = Task { try await fixture.coordinator.submit(original, selections: selections) }
        await fulfillment(of: [arrived], timeout: 25)
        work.cancel()
        await gate.release()
        let ledger = try await work.value
        XCTAssertEqual(ledger.results.dropFirst().map(\.outcome), [
            .skipped(.cancelled, disposition: .notStarted), .skipped(.cancelled, disposition: .notStarted)
        ])
        let receipt = try XCTUnwrap(ledger.committedOutputs.first)
        let firstURL = try XCTUnwrap(firstOutput.selectedOutputURL)
        let bytes = try readBatchArtifact(receipt, job: original, input: first, at: firstURL)
        let coordinator = try BatchCoordinator(application: fixture.application)
        for output in oldOutputs {
            try await assertContinuationRefused(.permissionDenied, by: coordinator,
                job: original, input: pending, destination: output)
        }
        XCTAssertEqual(fixture.application.batchResults(jobID: original.jobID), ledger.results)
        XCTAssertEqual(try readBatchArtifact(receipt, job: original, input: first, at: firstURL), bytes)
    }

    func testSessionBatchContinuesOnlySelectedUnstartedRow() async throws {
        let arrived = expectation(description: "First split reached durable publication")
        let gate = BatchPublicationGate(arrived)
        let fixture = try await pageFixture(observer: gate)
        let another = try await openBatchPageSource(T048SyntheticPDF.a, named: "third-source.pdf", in: fixture)
        let rows = try [fixture.a, fixture.b, another].enumerated().map { index, document in
            try row(document, sequence: index + 1, name: "original-part-\(index + 1).pdf",
                    selection: .ranges([[document.pageIDs[0]]]))
        }
        let originalJob = try job(rows, .split())
        let outputs = rows.map { fixture.output($0.outputName) }
        let selections = BatchCoordinator.Selections(outputs: Dictionary(uniqueKeysWithValues:
            zip(rows.map(\.inputID), outputs.map { [$0] })))
        let work = Task { try await fixture.coordinator.submit(originalJob, selections: selections) }
        await fulfillment(of: [arrived], timeout: 25)
        let held = try? fixture.reader.client.qualificationSnapshot().submittedJobs
        XCTAssertNil(fixture.application.batchResults(jobID: originalJob.jobID))
        work.cancel()
        await gate.release()
        let original = try await work.value
        XCTAssertEqual(try fixture.reader.client.qualificationSnapshot().submittedJobs, held)
        let receipt = try XCTUnwrap(original.committedOutputs.first)
        let firstURL = try XCTUnwrap(outputs[0].selectedOutputURL)
        let firstBytes = try readBatchArtifact(receipt, job: originalJob, input: rows[0], at: firstURL)
        XCTAssertEqual(original.aggregate, .cancelled)
        XCTAssertEqual(original.results.dropFirst().map(\.outcome), [
            .skipped(.cancelled, disposition: .notStarted), .skipped(.cancelled, disposition: .notStarted)
        ])
        for output in outputs.dropFirst() {
            XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(output.selectedOutputURL).path))
        }

        let coordinator = try BatchCoordinator(application: fixture.application)
        let destination = fixture.output("continued.pdf")
        let newJobID = UUID(), newInputID = UUID(), newKey = UUID()
        let continuation = try await coordinator.continueBatch(jobID: originalJob.jobID, inputID: rows[1].inputID,
            newJobID: newJobID, newInputID: newInputID, idempotencyKey: newKey, destination: destination)
        XCTAssertEqual(continuation.job.jobID, newJobID)
        XCTAssertEqual(continuation.job.request.idempotencyKey, newKey)
        XCTAssertEqual(continuation.results.map(\.inputID), [newInputID])
        XCTAssertEqual(continuation.aggregate, .success)
        let continued = try XCTUnwrap(continuation.job.inputs.first)
        XCTAssertEqual(continued.source, rows[1].source)
        XCTAssertEqual(continued.selection, rows[1].selection)
        let newReceipt = try XCTUnwrap(continuation.committedOutputs.first)
        XCTAssertNotEqual(newReceipt.receiptID, receipt.receiptID)
        try checkBatchPDF(newReceipt, job: continuation.job, input: continued, output: destination,
                          labels: [T048SyntheticPDF.b1.label])

        try await assertContinuationRefused(.permissionDenied, by: coordinator,
            job: originalJob, input: rows[2], destination: nil)
        try await assertContinuationRefused(.permissionDenied, by: coordinator,
            job: originalJob, input: rows[2], destination: outputs[2])
        try await assertContinuationRefused(.revisionConflict, by: coordinator, job: originalJob,
            input: rows[2], destination: fixture.output("same-job.pdf"), newJobID: originalJob.jobID)
        try await assertContinuationRefused(.revisionConflict, by: coordinator, job: originalJob,
            input: rows[2], destination: fixture.output("same-input.pdf"), newInputID: rows[2].inputID)
        try await assertContinuationRefused(.revisionConflict, by: coordinator, job: originalJob,
            input: rows[2], destination: fixture.output("same-key.pdf"), key: originalJob.request.idempotencyKey)
        try await assertContinuationRefused(.revisionConflict, by: coordinator, job: originalJob,
            input: rows[0], destination: fixture.output("already-done.pdf"))

        let foreign = ReaderApplicationState(service: fixture.reader)
        XCTAssertNil(foreign.batchResults(jobID: originalJob.jobID))
        try await assertContinuationRefused(.revisionConflict, by: BatchCoordinator(application: foreign),
            job: originalJob, input: rows[2], destination: fixture.output("foreign.pdf"))

        let collidingOutput = fixture.output(firstURL.lastPathComponent)
        let beforeCollision = try fixture.reader.client.qualificationSnapshot().submittedJobs
        let collision = try await coordinator.continueBatch(jobID: originalJob.jobID, inputID: rows[2].inputID,
            newJobID: UUID(), newInputID: UUID(), idempotencyKey: UUID(), destination: collidingOutput)
        XCTAssertEqual(collision.results.map(\.outcome), [.failed(.nameCollision, committed: [])])
        XCTAssertEqual(try fixture.reader.client.qualificationSnapshot().submittedJobs, beforeCollision)
        try await fixture.reader.close(session: another.sessionID, operationID: UUID())
        try await assertContinuationRefused(.revisionConflict, by: coordinator,
            job: originalJob, input: rows[2], destination: fixture.output("closed-source.pdf"))

        XCTAssertEqual(fixture.application.batchResults(jobID: originalJob.jobID), original.results)
        XCTAssertEqual(fixture.application.batchResults(jobID: newJobID), continuation.results)
        XCTAssertEqual(try readBatchArtifact(receipt, job: originalJob, input: rows[0], at: firstURL), firstBytes)
        for output in outputs.dropFirst() {
            XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(output.selectedOutputURL).path))
        }
    }

    func testSessionBatchCannotReplayOriginalRowAfterCollisionRetryPublishes() async throws {
        let fixture = try await pageFixture()
        let input = try row(fixture.a, sequence: 1, name: "occupied.pdf",
                            selection: .ranges([[fixture.a.pageIDs[0]]]))
        let originalJob = try job([input], .split())
        let occupied = fixture.output(input.outputName)
        let occupiedURL = try XCTUnwrap(occupied.selectedOutputURL)
        let sentinel = Data("Already here".utf8)
        try sentinel.write(to: occupiedURL, options: .withoutOverwriting)

        let client = fixture.reader.client
        let before = try client.qualificationSnapshot().submittedJobs
        let original = try await fixture.coordinator.submit(originalJob,
            selections: .init(outputs: [input.inputID: [occupied]]))
        XCTAssertEqual(original.results.map(\.outcome), [.failed(.nameCollision, committed: [])])
        XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, before)

        let coordinator = try BatchCoordinator(application: fixture.application)
        let failedRetry = try await coordinator.continueBatch(jobID: originalJob.jobID, inputID: input.inputID,
            newJobID: UUID(), newInputID: UUID(), idempotencyKey: UUID(),
            destination: fixture.output(input.outputName))
        XCTAssertEqual(failedRetry.results.map(\.outcome), [.failed(.nameCollision, committed: [])])
        XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, before)
        let failedInput = try XCTUnwrap(failedRetry.job.inputs.first)

        let destination = fixture.output("published-retry.pdf")
        let destinationURL = try XCTUnwrap(destination.selectedOutputURL)
        let published = try await fixture.coordinator.continueBatch(
            jobID: failedRetry.job.jobID, inputID: failedInput.inputID,
            newJobID: UUID(), newInputID: UUID(), idempotencyKey: UUID(), destination: destination)
        XCTAssertEqual(published.aggregate, .success)
        XCTAssertEqual(published.committedOutputs.count, 1)
        let publishedInput = try XCTUnwrap(published.job.inputs.first)
        let receipt = try XCTUnwrap(published.committedOutputs.first)
        try checkBatchPDF(receipt, job: published.job, input: publishedInput,
                          output: destination, labels: [T048SyntheticPDF.a1.label])
        let firstCopy = try Data(contentsOf: destinationURL)

        for (priorJob, priorInput, name) in [
            (originalJob, input, "duplicate-from-original.pdf"),
            (failedRetry.job, failedInput, "duplicate-from-retry.pdf")
        ] {
            let vacant = fixture.output(name)
            let url = try XCTUnwrap(vacant.selectedOutputURL)
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
            let replayJobID = UUID()
            try await assertContinuationRefused(.revisionConflict, by: coordinator,
                job: priorJob, input: priorInput, destination: vacant, newJobID: replayJobID)
            XCTAssertNil(fixture.application.batchResults(jobID: replayJobID))
        }
        XCTAssertEqual(fixture.application.batchResults(jobID: originalJob.jobID), original.results)
        XCTAssertEqual(fixture.application.batchResults(jobID: failedRetry.job.jobID), failedRetry.results)
        XCTAssertEqual(fixture.application.batchResults(jobID: published.job.jobID), published.results)
        XCTAssertEqual(try readBatchArtifact(receipt, job: published.job, input: publishedInput,
                                             at: destinationURL), firstCopy)
        XCTAssertEqual(try Data(contentsOf: occupiedURL), sentinel)
    }

    func testSessionBatchContinuationRefusesSharedIDsAndChangedLiveRevision() async throws {
        let fixture = try await pageFixture()
        let input = try row(fixture.a, sequence: 1, name: "occupied.pdf",
                            selection: .ranges([[fixture.a.pageIDs[0]]]))
        let originalJob = try job([input], .split())
        let occupied = fixture.output(input.outputName)
        let occupiedURL = try XCTUnwrap(occupied.selectedOutputURL)
        let sentinel = Data("Already here".utf8)
        try sentinel.write(to: occupiedURL, options: .withoutOverwriting)

        let client = fixture.reader.client
        let before = try client.qualificationSnapshot().submittedJobs
        let original = try await fixture.coordinator.submit(originalJob,
            selections: .init(outputs: [input.inputID: [occupied]]))
        XCTAssertEqual(original.results.map(\.outcome), [.failed(.nameCollision, committed: [])])
        XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, before)

        let coordinator = try BatchCoordinator(application: fixture.application)
        let replay = fixture.output("occupied.pdf")
        do {
            _ = try await coordinator.submit(originalJob, selections: .init(outputs: [input.inputID: [replay]]))
            XCTFail("A second coordinator admitted the same job")
        } catch {
            XCTAssertEqual((error as? OperationError)?.code, .revisionConflict)
        }
        XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, before)
        XCTAssertEqual(try Data(contentsOf: occupiedURL), sentinel)

        try await assertContinuationRefused(.revisionConflict, by: coordinator,
            job: originalJob, input: input, destination: fixture.output("reused-job.pdf"),
            newJobID: originalJob.jobID)
        try await assertContinuationRefused(.revisionConflict, by: coordinator,
            job: originalJob, input: input, destination: fixture.output("reused-key.pdf"),
            key: originalJob.request.idempotencyKey)
        try await assertContinuationRefused(.revisionConflict, by: coordinator,
            job: originalJob, input: input, destination: fixture.output("reused-input.pdf"),
            newInputID: input.inputID)

        let source = input.source
        let selected = PageSelection(source: source, range: .init(pageIDs: [fixture.a.pageIDs[0]]))
        let edit = try await fixture.reader.pages(.init(operationID: UUID(), sessionID: source.sessionID,
            expectedRevisionID: source.revisionID, command: .pages(command: .rotate(selection: selected, degrees: 90)),
            idempotencyKey: UUID()))
        if let failure = edit.failure { throw failure }
        let edited = try XCTUnwrap(edit.session)
        XCTAssertEqual(edited.sessionID, source.sessionID)
        XCTAssertNotEqual(try XCTUnwrap(edited.currentRevisionID), source.revisionID)
        XCTAssertTrue(edited.pageIDs.contains(fixture.a.pageIDs[0]))
        let live = try await fixture.reader.snapshot(session: source.sessionID)
        XCTAssertEqual(live.currentRevisionID, edited.currentRevisionID)

        let freshJobID = UUID()
        try await assertContinuationRefused(.revisionConflict, by: coordinator,
            job: originalJob, input: input, destination: fixture.output("stale-source.pdf"), newJobID: freshJobID)
        XCTAssertNil(fixture.application.batchResults(jobID: freshJobID))
        XCTAssertEqual(fixture.application.batchResults(jobID: originalJob.jobID), original.results)
        XCTAssertEqual(try Data(contentsOf: occupiedURL), sentinel)
    }

    func testSessionBatchContinuesUndispatchedRowAfterExplicitWorkerRecovery() async throws {
        let fixture = try await pageFixture()
        let names = ["a.pdf", "b.pdf"]
        let originals = try names.map { name in
            let url = fixture.root.appendingPathComponent(name)
            return (url, try Data(contentsOf: url))
        }
        let firstOutput = fixture.output("failed.pdf")
        let pendingOutput = fixture.output("undispatched.pdf")
        let outputs = [firstOutput, pendingOutput]
        let paths = try outputs.map { try XCTUnwrap($0.selectedOutputURL).path }
        let inputs = try zip([fixture.a, fixture.b], outputs).enumerated().map { index, pair in
            let (document, output) = pair
            var input = BatchViewModel.Input(name: names[index],
                source: try binding(document), pages: document.pageIDs)
            input.destination = output
            return input
        }
        let model = BatchViewModel(inputs: inputs, operation: .split)
        let application = fixture.application
        let window = ReaderWindowState(application: application)
        let native = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
                              styleMask: [.titled], backing: .buffered, defer: false)
        native.isReleasedWhenClosed = false
        native.contentView = NSHostingView(rootView: BatchView(model: model, window: window))
        window.nativeWindow = native
        native.orderFront(nil)
        defer { native.orderOut(nil) }

        XCTAssertTrue(native.isVisible)
        XCTAssertTrue(model.canStart)
        XCTAssertTrue(window.canUseBatchPanels)
        let client = fixture.reader.client
        let before = try client.qualificationSnapshot().submittedJobs
        let queries = client.recoveryQueryCountForQualification()
        // Drop the reply at the client boundary after a real signed worker transfer.
        // Leave the facade open so the existing recovery action can query that service.
        client.alterNextFoundationReplyForQualification { _ in
            throw OperationError(code: .workerCrashed)
        }
        model.start(in: window)
        guard model.running else { return XCTFail("Split submission did not start") }
        let finished = XCTestExpectation(description: "The view model finishes the failed Split")
        withObservationTracking {
            _ = model.running
        } onChange: {
            finished.fulfill()
        }
        await fulfillment(of: [finished], timeout: 25)
        guard !model.running else { return XCTFail("Split submission did not finish") }
        XCTAssertNil(model.activeInputID)
        let original = try XCTUnwrap(model.ledger)
        let originalJob = original.job
        let first = try XCTUnwrap(originalJob.inputs.first)
        let pending = try XCTUnwrap(originalJob.inputs.dropFirst().first)
        let pendingResult = try XCTUnwrap(original.results.dropFirst().first)
        XCTAssertEqual(original.aggregate, .failure)
        XCTAssertTrue(original.committedOutputs.isEmpty)
        XCTAssertEqual(original.results.map(\.inputID), inputs.map(\.id))
        XCTAssertEqual(original.results.map(\.outcome), [
            .failed(.workerCrashed, committed: []), .skipped(.recoveryRequired, disposition: .notStarted)
        ])
        XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, before + 1)
        XCTAssertTrue(application.requiresRecovery)
        XCTAssertNil(application.batchContinuationIntent(jobID: originalJob.jobID, inputID: first.inputID))
        XCTAssertNotNil(application.batchContinuationIntent(jobID: originalJob.jobID, inputID: pending.inputID))
        guard !window.canUseBatchPanels else { return XCTFail("Recovery must gate the batch panel path") }
        // Exercise the model entry point while the window state gates Save As.
        await model.continueRow(pendingResult, name: inputs[1].name, in: window)
        XCTAssertNil(native.attachedSheet)
        XCTAssertFalse(model.isBusy)
        XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, before + 1)
        XCTAssertTrue(paths.allSatisfy { !FileManager.default.fileExists(atPath: $0) })
        try await assertContinuationRefused(.recoveryRequired, by: fixture.coordinator,
            job: originalJob, input: pending, destination: fixture.output("blocked-recovery.pdf"))
        XCTAssertEqual(client.recoveryQueryCountForQualification(), queries)

        window.recover()
        XCTAssertTrue(application.admission.isBusy)
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(8))
        while application.admission.isBusy, clock.now < deadline { await Task.yield() }
        XCTAssertFalse(application.admission.isBusy)
        XCTAssertFalse(application.requiresRecovery)
        XCTAssertTrue(window.canUseBatchPanels)
        XCTAssertTrue(client.foundationDrained)
        XCTAssertEqual(client.recoveryQueryCountForQualification(), queries + 1)
        XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, before + 1)
        XCTAssertTrue(paths.allSatisfy { !FileManager.default.fileExists(atPath: $0) })
        XCTAssertEqual(model.ledger, original)
        XCTAssertTrue(model.followUps.isEmpty)
        XCTAssertNotNil(application.batchContinuationIntent(jobID: originalJob.jobID, inputID: pending.inputID))

        try await assertContinuationRefused(.revisionConflict, by: fixture.coordinator,
            job: originalJob, input: first, destination: fixture.output("unsafe-retry.pdf"))
        try await assertContinuationRefused(.permissionDenied, by: fixture.coordinator,
            job: originalJob, input: pending, destination: pendingOutput)
        // Use the coordinator with a fresh fixture selection. The hosted view's
        // Continue control and acceptance of a native Save As sheet are separate.
        let destination = fixture.output("after-recovery.pdf")
        let newJobID = UUID(), newInputID = UUID(), newKey = UUID()
        let continued = try await fixture.coordinator.continueBatch(jobID: originalJob.jobID, inputID: pending.inputID,
            newJobID: newJobID, newInputID: newInputID, idempotencyKey: newKey, destination: destination)
        XCTAssertEqual(continued.job.jobID, newJobID)
        XCTAssertEqual(continued.job.request.idempotencyKey, newKey)
        XCTAssertEqual(continued.results.map(\.inputID), [newInputID])
        XCTAssertEqual(continued.aggregate, .success)
        XCTAssertEqual(continued.committedOutputs.count, 1)
        let continuedInput = try XCTUnwrap(continued.job.inputs.first)
        XCTAssertEqual(continuedInput.source, pending.source)
        XCTAssertEqual(continuedInput.selection, pending.selection)
        try checkBatchPDF(XCTUnwrap(continued.committedOutputs.first), job: continued.job,
                          input: continuedInput, output: destination,
                          labels: [T048SyntheticPDF.b1.label])
        XCTAssertNil(application.batchContinuationIntent(jobID: originalJob.jobID, inputID: pending.inputID))
        try await assertContinuationRefused(.revisionConflict, by: fixture.coordinator,
            job: originalJob, input: pending, destination: fixture.output("replay.pdf"))
        XCTAssertTrue(paths.allSatisfy { !FileManager.default.fileExists(atPath: $0) })
        XCTAssertEqual(application.batchResults(jobID: originalJob.jobID), original.results)
        XCTAssertEqual(application.batchResults(jobID: newJobID), continued.results)
        XCTAssertEqual(model.ledger, original)
        for (url, bytes) in originals {
            XCTAssertEqual(try Data(contentsOf: url), bytes)
        }
    }

    private func assertContinuationRefused(_ code: OperationErrorCode, by coordinator: BatchCoordinator,
                                           job: BatchJob, input: JobInput, destination: FileAccessSelection?,
                                           newJobID: UUID = UUID(), newInputID: UUID = UUID(),
                                           key: UUID = UUID(), line: UInt = #line) async throws {
        let client = coordinator.reader.client
        let before = try client.qualificationSnapshot().submittedJobs
        do {
            _ = try await coordinator.continueBatch(jobID: job.jobID, inputID: input.inputID,
                newJobID: newJobID, newInputID: newInputID, idempotencyKey: key, destination: destination)
            XCTFail("Continuation should have refused with \(code)", line: line)
        } catch {
            XCTAssertEqual((error as? OperationError)?.code, code, line: line)
        }
        XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, before, line: line)
        if let url = destination?.selectedOutputURL {
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), line: line)
        }
    }
    #endif

    private func openBatchPageSource(_ pages: [T048SyntheticPDF.Page], named name: String,
                                     in fixture: PageFixture) async throws -> DocumentSession {
        let url = fixture.root.appendingPathComponent(name)
        let bytes = T048SyntheticPDF.pdf(pages)
        try bytes.write(to: url, options: .withoutOverwriting)
        addTeardownBlock { XCTAssertEqual(try Data(contentsOf: url), bytes) }
        return try await fixture.reader.open(.init(id: UUID(), selectedURL: url, role: .sourceRead))
    }

    private func readBatchArtifact(_ receipt: BatchOutputReceipt, job: BatchJob, input: JobInput,
                                   at url: URL) throws -> Data {
        let bytes = try Data(contentsOf: url)
        var metadata = stat()
        XCTAssertEqual(lstat(url.path, &metadata), 0)
        XCTAssertEqual(receipt.identity.resourceIdentifier, FoundationStageHostIO.identity(metadata))
        XCTAssertEqual(receipt.identity.contentHash, FoundationStageHostIO.hash(bytes))
        XCTAssertEqual(receipt.byteCount, Int64(bytes.count))
        XCTAssertEqual(receipt.name, url.lastPathComponent)
        XCTAssertEqual(receipt.jobID, job.jobID)
        XCTAssertEqual(receipt.inputIDs, [input.inputID])
        return bytes
    }

    private func checkBatchPDF(_ receipt: BatchOutputReceipt, job: BatchJob, input: JobInput,
                               output: FileAccessSelection, labels: [String]) throws {
        let bytes = try readBatchArtifact(receipt, job: job, input: input, at: XCTUnwrap(output.selectedOutputURL))
        let pdf = try XCTUnwrap(PDFDocument(data: bytes))
        let actual = (0..<pdf.pageCount).map { pdf.page(at: $0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) }
        XCTAssertEqual(actual, labels.map(Optional.some))
    }

    // Same unruled geometry as the one-table T101 fixture, with distinct rows
    // on each page so swapping or duplicating the numbered files is observable.
    private func twoUnruledTablesPDF() -> Data {
        func page(contents: Int) -> String {
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 360 400] /Resources << /Font << /F1 5 0 R >> >> /Contents \(contents) 0 R >>"
        }
        func stream(_ labels: [String]) -> String {
            let text = labels.enumerated().map { index, label in
                "BT\n/F1 12 Tf\n1 0 0 1 \(55 + index % 2 * 100) \(307 - index / 2 * 40) Tm\n(\(label)) Tj\nET\n"
            }.joined()
            return "<< /Length \(text.utf8.count) >>\nstream\n\(text)endstream"
        }
        let objects = ["<< /Type /Catalog /Pages 2 0 R >>",
                       "<< /Type /Pages /Count 2 /Kids [3 0 R 6 0 R] >>",
                       page(contents: 4), stream(["Item", "Value", "Code", "007"]),
                       "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
                       page(contents: 7), stream(["Part", "Units", "Nut", "018"])]
        var data = Data("%PDF-1.4\n".utf8)
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(data.count)
            data.append(contentsOf: "\(index + 1) 0 obj\n\(object)\nendobj\n".utf8)
        }
        let xref = data.count
        data.append(contentsOf: "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8)
        for offset in offsets { data.append(contentsOf: String(format: "%010d 00000 n \n", offset).utf8) }
        data.append(contentsOf: "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8)
        return data
    }

    private func row(_ document: DocumentSession, sequence: Int, name: String, selection: BatchPageSelection? = nil) throws -> JobInput {
        try .init(inputID: UUID(), sequence: sequence, source: binding(document), outputName: name, selection: selection)
    }

    private func binding(_ document: DocumentSession) throws -> OperationSourceBinding {
        .init(sessionID: document.sessionID, revisionID: try XCTUnwrap(document.currentRevisionID))
    }

    private func job(_ rows: [JobInput], _ operation: BatchOperation) throws -> BatchJob {
        let intent = try BatchRequest(inputs: rows, operation: operation)
        let source = try XCTUnwrap(intent.sourceBindings.first)
        let others = Array(intent.sourceBindings.dropFirst())
        return try BatchJob(request: .init(operationID: UUID(), sessionID: source.sessionID,
            expectedRevisionID: source.revisionID, command: .batch(intent), idempotencyKey: UUID(),
            additionalSources: others), createdAt: Date())
    }

    private func check(_ receipt: BatchOutputReceipt, at url: URL, pages: Int) throws {
        let bytes = try Data(contentsOf: url)
        XCTAssertEqual(receipt.name, url.lastPathComponent)
        XCTAssertEqual(receipt.byteCount, Int64(bytes.count))
        XCTAssertEqual(receipt.identity.contentHash, FoundationStageHostIO.hash(bytes))
        XCTAssertFalse(receipt.identity.resourceIdentifier.isEmpty)
        XCTAssertEqual(PDFDocument(data: bytes)?.pageCount, pages)
    }

    // Create starts from explicit selections and intents, with no reader session.
    private func createFixture(observer: any FileAccessIOObserver = FileAccessNoopIOObserver()) throws -> (URL, BatchCoordinator) {
        let root = try physicalTestTemporaryDirectory().appendingPathComponent("T086-Create-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let work = root.appendingPathComponent("private")
        let reader = try ReaderDocumentService(store: SessionStore(rootURL: work), workspaceURL: work,
                                               client: DocumentWorkerClient(), ioObserver: observer)
        addTeardownBlock { try await reader.finish() }
        return (root, try BatchCoordinator(application: .init(service: reader)))
    }

    private func pageFixture(observer: any FileAccessIOObserver = FileAccessNoopIOObserver(),
                             expectRecoveryOnFinish: Bool = false,
                             sourcePages: [T048SyntheticPDF.Page] = T048SyntheticPDF.a,
                             sourcePDF: Data? = nil) async throws -> PageFixture {
        let root = try physicalTestTemporaryDirectory().appendingPathComponent("T086-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let originals = [
            root.appendingPathComponent("a.pdf"): sourcePDF ?? T048SyntheticPDF.pdf(sourcePages),
            root.appendingPathComponent("b.pdf"): T048SyntheticPDF.pdf(T048SyntheticPDF.b)
        ]
        let work = root.appendingPathComponent("private")
        let reader = try ReaderDocumentService(store: SessionStore(rootURL: work), workspaceURL: work,
                                               client: DocumentWorkerClient(), grants: FileGrantStore(ioObserver: observer),
                                               ioObserver: observer)
        addTeardownBlock {
            defer { try? FileManager.default.removeItem(at: root) }
            for (url, bytes) in originals {
                XCTAssertEqual(FoundationStageHostIO.hash(try Data(contentsOf: url)), FoundationStageHostIO.hash(bytes))
            }
            if expectRecoveryOnFinish {
                do {
                    try await reader.finish()
                    XCTFail("A stopped worker left no recovery requirement")
                } catch { XCTAssertEqual((error as? OperationError)?.code, .recoveryRequired) }
            } else {
                try await reader.finish()
            }
        }
        for (url, bytes) in originals { try bytes.write(to: url, options: .withoutOverwriting) }
        func open(_ name: String) async throws -> DocumentSession {
            try await reader.open(.init(id: UUID(), selectedURL: root.appendingPathComponent(name), role: .sourceRead))
        }
        let a = try await open("a.pdf")
        let b = try await open("b.pdf")
        let application = ReaderApplicationState(service: reader)
        return PageFixture(root: root, reader: reader, a: a, b: b, application: application,
                           coordinator: try BatchCoordinator(application: application))
    }

    private struct PageFixture {
        let root: URL
        let reader: ReaderDocumentService
        let a: DocumentSession
        let b: DocumentSession
        let application: ReaderApplicationState
        let coordinator: BatchCoordinator

        func output(_ name: String) -> FileAccessSelection {
            .init(id: UUID(), selectedURL: root.appendingPathComponent(name), role: .outputWrite)
        }
    }
}

private actor BatchPublicationCleanupFault: FileAccessIOObserver {
    private var target: (workspace: URL, destination: URL)?
    private var payload: URL?
    private(set) var injected: (operationID: UUID, payload: URL, publishedBytes: Data)?

    func arm(workspace: URL, destination: URL) {
        target = (workspace, destination)
    }

    func reached(_ checkpoint: FileAccessIOCheckpoint, operationID: UUID) async throws {
        guard let (workspace, destination) = target, injected == nil else { return }
        switch checkpoint {
        case .afterStageWrite:
            let candidates = try FileManager.default.contentsOfDirectory(atPath: workspace.path)
                .filter { UUID(uuidString: $0) != nil }
                .map { workspace.appendingPathComponent($0).appendingPathComponent("copy") }
                .filter { FileManager.default.fileExists(atPath: $0.path) }
            XCTAssertEqual(candidates.count, 1)
            payload = try XCTUnwrap(candidates.first)
        case .beforeDestinationReadback:
            let payload = try XCTUnwrap(payload)
            XCTAssertFalse(FileManager.default.fileExists(atPath: payload.path))
            let bytes = try Data(contentsOf: destination)
            // The renamed file is already at the selected leaf. A directory at
            // the vacated private payload name leaves readback intact and makes unlink fail.
            try FileManager.default.createDirectory(at: payload, withIntermediateDirectories: false)
            injected = (operationID, payload, bytes)
        default: break
        }
    }
}

private actor BatchHTMLBeforeMarkupObserver: FileAccessIOObserver {
    private var target: (folder: URL, displaced: URL?)?
    private(set) var interrupted = false

    func arm(folder: URL, displaced: URL?) {
        target = (folder, displaced)
    }

    func reached(_ checkpoint: FileAccessIOCheckpoint, operationID: UUID) async throws {
        guard checkpoint == .beforeAtomicPublish, let (folder, displaced) = target else { return }
        target = nil
        let files = FileManager.default
        XCTAssertEqual(try files.contentsOfDirectory(atPath: folder.path), [])
        if let displaced {
            try files.moveItem(at: folder, to: displaced)
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
            try Data("replacement".utf8).write(to: folder.appendingPathComponent("sentinel"), options: .withoutOverwriting)
        } else {
            withUnsafeCurrentTask { $0?.cancel() }
        }
        interrupted = true
    }
}

private actor BatchLateCollisionObserver: FileAccessIOObserver {
    private let checkpoint: FileAccessIOCheckpoint
    private var collision: (destination: URL, contents: Data)?

    init(checkpoint: FileAccessIOCheckpoint = .beforeDestinationReadback) {
        self.checkpoint = checkpoint
    }

    func arm(destination: URL, contents: Data) {
        collision = (destination, contents)
    }

    func reached(_ checkpoint: FileAccessIOCheckpoint, operationID: UUID) async throws {
        guard checkpoint == self.checkpoint, let collision else { return }
        self.collision = nil
        try collision.contents.write(to: collision.destination, options: .withoutOverwriting)
    }
}

private actor BatchBetweenRowsObserver: FileAccessIOObserver {
    private var jobID: UUID?
    private var priorOutput: URL?
    private var edit: (@MainActor @Sendable () async throws -> RevisionID)?
    private(set) var editedRevision: RevisionID?

    func arm(jobID: UUID, after priorOutput: URL,
             edit: @escaping @MainActor @Sendable () async throws -> RevisionID) {
        self.jobID = jobID
        self.priorOutput = priorOutput
        self.edit = edit
    }

    func reached(_ checkpoint: FileAccessIOCheckpoint, operationID: UUID) async throws {
        // Batch source admission uses the job ID. Worker edits and the
        // publisher use their own IDs, including receipt readback.
        guard checkpoint == .beforeSourceRead, operationID == jobID,
              let priorOutput, FileManager.default.fileExists(atPath: priorOutput.path), let edit else { return }
        self.edit = nil
        editedRevision = try await edit()
    }
}

#if DEBUG
private actor BatchPublicationGate: FileAccessIOObserver {
    private var arrived: XCTestExpectation
    private var held: CheckedContinuation<Void, Never>?
    private var armed = true

    init(_ arrived: XCTestExpectation) { self.arrived = arrived }

    func reached(_ checkpoint: FileAccessIOCheckpoint, operationID: UUID) async throws {
        guard armed, checkpoint == .beforeDestinationReadback else { return }
        armed = false
        await withCheckedContinuation {
            held = $0
            arrived.fulfill()
        }
    }

    var isHolding: Bool { held != nil }

    func advance(to nextArrival: XCTestExpectation) {
        release()
        arrived = nextArrival
        armed = true
    }

    func release() {
        armed = false
        held?.resume()
        held = nil
    }
}
#endif
