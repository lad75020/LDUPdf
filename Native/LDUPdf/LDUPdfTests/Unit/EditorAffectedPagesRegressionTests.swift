import Foundation
import XCTest
@testable import LDUPdf

/// Pure accessor regression. Synthetic tokens confer no worker authority and
/// these values do not claim native pipeline qualification.
@MainActor final class EditorAffectedPagesRegressionTests: XCTestCase {
    private let first = PageID(rawValue: UUID())
    private let second = PageID(rawValue: UUID())
    private let session = SessionID(rawValue: UUID())
    private let revision = RevisionID(rawValue: UUID())

    func testChangeWebLinkUsesSelectedSecondPageForHTTPAndHTTPS() {
        for url in ["http://example.org/old", "https://example.org/new"] {
            check(.changeLink(token: token, target: .web(url: url)), expected: [second])
        }
    }

    func testChangeFitLinkUsesSelectedSecondPageRatherThanDestinationPage() {
        check(.changeLink(token: token, target: .internal(anchor: ReaderAnchor(fitPageID: first))), expected: [second])
    }

    func testChangeXYZLinkUsesSelectedSecondPageRatherThanDestinationPage() {
        check(.changeLink(token: token, target: .internal(anchor: ReaderAnchor(pageID: first,
            point: .init(x: 70, y: 90)))), expected: [second])
    }

    func testExistingTokenCommandsKeepSelectedPageAndNoPageCommandKeepsEmptyDelta() {
        let commands: [EditingCommand] = [
            .changeText(token: token, text: "changed"),
            .formatText(token: token, style: .init(fontName: "Helvetica", fontSize: 12, color: nil, alignment: .left)),
            .removeElement(token: token), .replaceImage(token: token, resourceID: UUID()),
            .cropImage(token: token, crop: .init(x: 0, y: 0, width: 0.5, height: 1)),
            .rotateImage(token: token, degrees: 90), .moveImage(token: token, bounds: quad)
        ]
        for value in commands { check(value, expected: [second]) }
        check(.setMetadata(fields: .init(title: "Title", author: nil, subject: nil, keywords: nil)), expected: [])
        check(.addLink(pageID: first, bounds: quad, target: .web(url: "https://example.org")), expected: [first])
    }

    private var quad: PDFQuad {
        .init(lowerLeft: .init(x: 20, y: 30), lowerRight: .init(x: 60, y: 30),
              upperRight: .init(x: 60, y: 50), upperLeft: .init(x: 20, y: 50))
    }
    private var token: SelectionToken {
        .init(sessionID: session, revisionID: revision, pageID: second,
              engineObjectLocator: "synthetic-accessor-only", boundingQuads: [quad], contentFingerprint: "known-accessor-value")
    }
    private func check(_ value: EditingCommand, expected: [PageID], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNotEqual(first, second, file: file, line: line)
        let command = EditorCommand(request: .init(operationID: UUID(), sessionID: session, expectedRevisionID: revision,
            command: .content(command: value), idempotencyKey: UUID()), options: .content(resource: nil))
        XCTAssertEqual(command.affectedPages, expected, file: file, line: line)
    }
}
