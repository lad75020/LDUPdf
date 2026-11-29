import AppKit
import SwiftUI
import XCTest
@testable import LDUPdf

@MainActor final class SecurityViewSnapshotTests: XCTestCase {
    func testRegionUsesRotatedCropRelativePointsAtDifferentZooms() throws {
        let geometry = PageGeometry(mediaBox: .init(x: 0, y: 0, width: 200, height: 100),
                                    cropBox: .init(x: 4, y: 6, width: 192, height: 88), rotationDegrees: 90)
        let page = CGRect(x: 10, y: 20, width: 176, height: 384)
        let first = CGPoint(x: 31, y: 61), last = CGPoint(x: 71, y: 141)
        let region = try XCTUnwrap(RedactionRegion.make(from: last, to: first, geometry: geometry, displayedIn: page))
        XCTAssertEqual(region, PDFRect(x: 10, y: 20, width: 21, height: 41))
        XCTAssertEqual(RedactionRegion.outline(region, geometry: geometry, displayedIn: page),
                       CGRect(x: 30, y: 60, width: 42, height: 82))

        let zoomed = CGRect(x: 70, y: 100, width: 352, height: 768)
        let zoomedRegion = RedactionRegion.make(from: CGPoint(x: 112, y: 182), to: CGPoint(x: 192, y: 342),
                                               geometry: geometry, displayedIn: zoomed)
        XCTAssertEqual(zoomedRegion, region)
        XCTAssertNil(RedactionRegion.make(from: first, to: CGPoint(x: page.maxX + 1, y: first.y + 50),
                                          geometry: geometry, displayedIn: page))
        XCTAssertNil(RedactionRegion.make(from: first, to: first, geometry: geometry, displayedIn: page))
    }

    func testSecurityReviewsInLightAndDark() async throws {
        try await ReaderVisualSnapshotHarness.requirePinnedEnvironment(settings: "T080/visual-settings.json")
        let manifest = presentationManifest()
        var captures: [(String, Data)] = []
        for scheme in [ColorScheme.light, .dark] {
            let suffix = scheme == .light ? "light" : "dark"
            let size = CGSize(width: 520, height: 520)
            let protect = try await ReaderVisualSnapshotHarness.captureRoot(
                ProtectionReviewView(cancel: {}, accept: { _ in }), scheme: scheme, size: size, requiresTile: false)
            let redact = try await ReaderVisualSnapshotHarness.captureRoot(
                RedactionReviewView(manifest: manifest, cancel: {}, accept: {}), scheme: scheme, size: size, requiresTile: false)
            let sanitize = try await ReaderVisualSnapshotHarness.captureRoot(
                SanitizationReviewView(cancel: {}, accept: {}), scheme: scheme, size: size, requiresTile: false)
            captures += [("security-protect-" + suffix, protect), ("security-redact-" + suffix, redact),
                         ("security-sanitize-" + suffix, sanitize)]
        }
        for (name, image) in captures {
            try await ReaderVisualSnapshotHarness.compare(image, name: name)
        }
    }

    private func presentationManifest() -> SanitizedRasterManifest {
        let pageID = PageID(rawValue: UUID())
        let box = PDFRect(x: 0, y: 0, width: 200, height: 100)
        let geometry = PageGeometry(mediaBox: box, cropBox: box, rotationDegrees: 0)
        let digest = String(repeating: "0", count: 64)
        let mark = RedactionMark(markID: UUID(), pageID: pageID, target: .region(.init(x: 80, y: 20, width: 40, height: 20)))
        let mask = SanitizedRasterPixelMask(x: 78, y: 18, width: 44, height: 24, edgeMarginPixels: 2, fill: .black)
        let page = SanitizedRasterPageManifest(pageID: pageID, sourceGeometry: geometry,
            outputWidthPoints: 200, outputHeightPoints: 100, pixelWidth: 200, pixelHeight: 100,
            masks: [mask], outputImageSHA256: digest)
        return SanitizedRasterManifest(schemaVersion: 1, operationID: UUID(),
            baseRevision: .init(revisionID: RevisionID(rawValue: UUID()), contentHash: digest),
            purpose: .redaction, marks: [mark], render: .init(dpi: 72, edgeMarginPixels: 2), pages: [page],
            allowedOutputObjectClasses: SanitizedPDFObjectClass.imageOnlyAllowlist,
            disclosedLosses: RedactionLoss.allCases, originalsAndBackupsRemainUnsanitized: true)
    }
}
