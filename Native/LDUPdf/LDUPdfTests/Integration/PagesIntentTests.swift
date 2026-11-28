import CoreGraphics
import Foundation
import XCTest
@testable import LDUPdf

/// Test-target source only. Parent must exclude this directory from the app.
/// Authored in the frozen snapshot; no native compile or test was run here.
final class PagesIntentTests: XCTestCase {
    func testLiteralRangeKeepsOrderAndRepeatedOccurrences() throws {
        XCTAssertEqual(try PagesRangeInput.ordinals("4, 2,4,1-2", count: 4), [3, 1, 3, 0, 1])
        XCTAssertEqual(try PagesRangeInput.permutation("3,1,4,2", count: 4), [2, 0, 3, 1])
    }
    func testMalformedOrHugeRangesCannotExpandOrReuseAValidSelection() throws {
        for invalid in ["", "0", "-1", "3-2", "5", "1,,2", "2-", "1-2-3", "all", "1\n", "1e0", "1-999999999999999999999999999", "１"] {
            XCTAssertThrowsError(try PagesRangeInput.ordinals(invalid, count: 4), invalid) {
                XCTAssertEqual(($0 as? PagesInputError)?.message, "Choose a nonempty valid page range.")
            }
        }
        XCTAssertThrowsError(try PagesRangeInput.ordinals("1-1001", count: 1001))
        XCTAssertThrowsError(try PagesRangeInput.ordinals(String(repeating: "1,", count: 1001), count: 4))
        for invalid in ["1,2,2,4", "1,2,3", "1,2,3,5"] {
            XCTAssertThrowsError(try PagesRangeInput.permutation(invalid, count: 4)) {
                XCTAssertEqual(($0 as? PagesInputError)?.message, "Reorder must contain each current page exactly once.")
            }
        }
    }
    func testWorkerRegionProjectionUsesCropOriginAndRotation() throws {
        let geometry = PageGeometry(mediaBox: .init(x: 10, y: 20, width: 100, height: 200),
            cropBox: .init(x: 10, y: 20, width: 100, height: 200), rotationDegrees: 90)
        let region = try XCTUnwrap(PagesRaster.region(.init(x: 10, y: 20, width: 10, height: 20),
            geometry: geometry, target: CGRect(x: 0, y: 0, width: 200, height: 100)))
        XCTAssertEqual(region, CGRect(x: 0, y: 0, width: 20, height: 10))
        XCTAssertNil(PagesRaster.region(.init(x: -100, y: -100, width: 10, height: 10),
            geometry: geometry, target: CGRect(x: 0, y: 0, width: 200, height: 100)))
    }
}
